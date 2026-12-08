#include "FragMP4.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// AVFoundation reads the header of every fragment before it plays a fragmented MP4, which over a stream means the whole song.
// Each TIDAL DASH part carries its fragment header in its first bytes, so one plain MP4 header with every sample is built from
// those, and each part's samples follow it as one chunk.

struct TTFrag {
	uint8_t *head;
	long long headLen, length;
	unsigned count;
	TTFragChunk *chunks;
};

typedef struct {
	uint8_t *p;
	long long len, cap;
	int bad;
} Buf;

typedef struct {
	uint32_t *v;
	unsigned n, cap;
} List;

typedef struct {
	List dur, size, per;
	unsigned chunks;
	long long stco;
	unsigned long long total, mvts, mdts;
} Ctx;

static uint64_t rd(const uint8_t *p, int n) {
	uint64_t v = 0;
	while (n--) v = v << 8 | *p++;
	return v;
}

static void wr(uint8_t *p, uint64_t v, int n) {
	while (n--) p[n] = (uint8_t)v, v >>= 8;
}

static void put(Buf *b, const void *d, long long n) {
	if (b->bad) return;
	if (b->len + n > b->cap) {
		long long cap = b->cap ? b->cap : 4096;
		while (cap < b->len + n) cap *= 2;
		uint8_t *p = realloc(b->p, (size_t)cap);
		if (!p) {
			b->bad = 1;
			return;
		}
		b->p = p, b->cap = cap;
	}
	if (d) memcpy(b->p + b->len, d, (size_t)n);
	else memset(b->p + b->len, 0, (size_t)n);
	b->len += n;
}

static void put32(Buf *b, uint32_t v) {
	uint8_t x[4];
	wr(x, v, 4);
	put(b, x, 4);
}

static long long boxOpen(Buf *b, const char *type) {
	long long at = b->len;
	put32(b, 0);
	put(b, type, 4);
	return at;
}

static void boxClose(Buf *b, long long at) {
	if (!b->bad) wr(b->p + at, (uint64_t)(b->len - at), 4);
}

static int add(List *l, uint32_t v) {
	if (l->n == l->cap) {
		unsigned cap = l->cap ? l->cap * 2 : 1024;
		uint32_t *p = realloc(l->v, cap * sizeof *p);
		if (!p) return 0;
		l->v = p, l->cap = cap;
	}
	l->v[l->n++] = v;
	return 1;
}

static long long box(const uint8_t *p, const uint8_t *end, int *hdr) {
	if (end - p < 8) return 0;
	long long size = (long long)rd(p, 4);
	*hdr = 8;
	if (size == 1) {
		if (end - p < 16) return 0;
		size = (long long)rd(p + 8, 8), *hdr = 16;
	} else if (!size) size = end - p;
	return size >= *hdr && size <= end - p ? size : 0;
}

static const uint8_t *find(const uint8_t *p, const uint8_t *end, const char *type, long long *size, int *hdr) {
	while (p < end) {
		long long s = box(p, end, hdr);
		if (!s) return NULL;
		if (!memcmp(p + 4, type, 4)) return *size = s, p;
		p += s;
	}
	return NULL;
}

static const uint8_t *at(const uint8_t *p, const uint8_t *end, const char *path, const uint8_t **stop) {
	while (*path) {
		long long s;
		int h;
		const uint8_t *b = find(p, end, path, &s, &h);
		if (!b) return NULL;
		p = b + h, end = b + s;
		path += path[4] == '/' ? 5 : 4;
	}
	*stop = end;
	return p;
}

static int count(const uint8_t *p, const uint8_t *end, const char *type) {
	int n = 0, h;
	for (long long s; p < end && (s = box(p, end, &h)); p += s) n += !memcmp(p + 4, type, 4);
	return n;
}

static int is(const uint8_t *p, const char *const *types) {
	for (; *types; types++)
		if (!memcmp(p + 4, *types, 4)) return 1;
	return 0;
}

static void tables(Buf *b, Ctx *c) {
	long long a = boxOpen(b, "stts"), n;
	put32(b, 0);
	long long cnt = b->len;
	put32(b, 0);
	unsigned entries = 0;
	for (unsigned i = 0, j; i < c->dur.n; i = j, entries++) {
		for (j = i; j < c->dur.n && c->dur.v[j] == c->dur.v[i]; j++);
		put32(b, j - i), put32(b, c->dur.v[i]);
	}
	if (!b->bad) wr(b->p + cnt, entries, 4);
	boxClose(b, a);

	a = boxOpen(b, "stsc");
	put32(b, 0);
	cnt = b->len;
	put32(b, 0);
	entries = 0;
	for (unsigned k = 0; k < c->per.n; k++)
		if (!k || c->per.v[k] != c->per.v[k - 1]) put32(b, k + 1), put32(b, c->per.v[k]), put32(b, 1), entries++;
	if (!b->bad) wr(b->p + cnt, entries, 4);
	boxClose(b, a);

	a = boxOpen(b, "stsz");
	put32(b, 0);
	int same = 1;
	for (unsigned i = 1; i < c->size.n && same; i++) same = c->size.v[i] == c->size.v[0];
	put32(b, same ? c->size.v[0] : 0), put32(b, c->size.n);
	for (unsigned i = 0; !same && i < c->size.n; i++) put32(b, c->size.v[i]);
	boxClose(b, a);

	a = boxOpen(b, "stco");
	put32(b, 0), put32(b, c->chunks);
	c->stco = b->len;
	n = 4LL * c->chunks;
	put(b, NULL, n);
	boxClose(b, a);
}

static int copy(Buf *b, const uint8_t *p, long long s, int h, Ctx *c) {
	static const char *const containers[] = { "moov", "trak", "mdia", "minf", "stbl", NULL };
	static const char *const dropped[] = { "mvex", "stts", "stsc", "stsz", "stz2", "stco", "co64", "stss", "ctts", "sdtp", "sbgp", "sgpd", "cslg", NULL };
	if (is(p, dropped)) return 1;
	if (is(p, containers)) {
		long long a = boxOpen(b, (const char *)p + 4);
		for (const uint8_t *q = p + h, *end = p + s; q < end;) {
			int qh;
			long long qs = box(q, end, &qh);
			if (!qs || !copy(b, q, qs, qh, c)) return 0;
			q += qs;
		}
		if (!memcmp(p + 4, "stbl", 4)) tables(b, c);
		boxClose(b, a);
		return !b->bad;
	}
	long long a = b->len;
	put(b, p, s);
	if (b->bad) return 0;
	uint8_t *q = b->p + a + h;
	int v = q[0] == 1;
	unsigned long long movie = c->mdts ? c->total * c->mvts / c->mdts : 0;
	if (!memcmp(p + 4, "mvhd", 4)) wr(q + (v ? 24 : 16), movie, v ? 8 : 4);
	else if (!memcmp(p + 4, "tkhd", 4)) wr(q + (v ? 28 : 20), movie, v ? 8 : 4);
	else if (!memcmp(p + 4, "mdhd", 4)) wr(q + (v ? 24 : 16), c->total, v ? 8 : 4);
	return 1;
}

static unsigned long long timescale(const uint8_t *q) { return rd(q + (q[0] == 1 ? 20 : 12), 4); }

static TTFrag *fail(Ctx *c, Buf *b, TTFragChunk *chunks) {
	free(c->dur.v), free(c->size.v), free(c->per.v), free(b->p), free(chunks);
	return NULL;
}

TTFrag *TTFragNew(unsigned parts, const long long *sizes, const uint8_t *const *heads, const long long *headLens) {
	Ctx c = { 0 };
	Buf b = { 0 };
	TTFragChunk *chunks = calloc(parts, sizeof *chunks);
	if (!chunks || parts < 2 || headLens[0] != sizes[0]) return fail(&c, &b, chunks);
	const uint8_t *init = heads[0], *initEnd = init + sizes[0], *e, *q;
	long long moovLen;
	int mh;
	const uint8_t *moov = find(init, initEnd, "moov", &moovLen, &mh);
	if (!moov || count(moov + mh, moov + moovLen, "trak") != 1) return fail(&c, &b, chunks);
	if (!(q = at(init, initEnd, "moov/mvhd", &e)) || e - q < 24) return fail(&c, &b, chunks);
	c.mvts = timescale(q);
	if (!(q = at(init, initEnd, "moov/trak/mdia/mdhd", &e)) || e - q < 24) return fail(&c, &b, chunks);
	c.mdts = timescale(q);
	uint32_t trexDur = 0, trexSize = 0;
	if ((q = at(init, initEnd, "moov/mvex/trex", &e)) && e - q >= 20) trexDur = (uint32_t)rd(q + 12, 4), trexSize = (uint32_t)rd(q + 16, 4);
	if (!c.mvts || !c.mdts) return fail(&c, &b, chunks);

	for (unsigned i = 1; i < parts; i++) {
		const uint8_t *p = heads[i], *end = p + headLens[i], *m = p, *tf, *tr, *te;
		long long ms = 0, s;
		int h;
		while (m < end && (ms = box(m, end, &h)) && memcmp(m + 4, "moof", 4)) m += ms;
		if (m >= end || !ms || count(m + h, m + ms, "traf") != 1) return fail(&c, &b, chunks);
		const uint8_t *traf = find(m + h, m + ms, "traf", &s, &h), *trafEnd = traf + s;
		traf += h;
		if (count(traf, trafEnd, "trun") != 1 || !(tf = at(traf, trafEnd, "tfhd", &te)) || te - tf < 8) return fail(&c, &b, chunks);
		uint32_t fl = (uint32_t)rd(tf, 4) & 0xFFFFFF, dd = trexDur, ds = trexSize;
		const uint8_t *r = tf + 8;
		long long base = m - p, need = 8 + (fl & 1 ? 8 : 0) + (fl & 2 ? 4 : 0) + (fl & 8 ? 4 : 0) + (fl & 0x10 ? 4 : 0);
		if (te - tf < need) return fail(&c, &b, chunks);
		if (fl & 1) base = (long long)rd(r, 8), r += 8;
		if (fl & 2) r += 4;
		if (fl & 8) dd = (uint32_t)rd(r, 4), r += 4;
		if (fl & 0x10) ds = (uint32_t)rd(r, 4);
		if (!(tr = at(traf, trafEnd, "trun", &te)) || te - tr < 8) return fail(&c, &b, chunks);
		fl = (uint32_t)rd(tr, 4) & 0xFFFFFF;
		uint32_t n = (uint32_t)rd(tr + 4, 4);
		r = tr + 8;
		long long off = base;
		if (fl & 1) off = base + (int32_t)rd(r, 4), r += 4;
		if (fl & 4) r += 4;
		int per = 4 * (!!(fl & 0x100) + !!(fl & 0x200) + !!(fl & 0x400) + !!(fl & 0x800));
		if (r > te || (long long)per * n > te - r) return fail(&c, &b, chunks);
		long long len = 0;
		for (uint32_t k = 0; k < n; k++) {
			uint32_t dur = dd, size = ds;
			if (fl & 0x100) dur = (uint32_t)rd(r, 4), r += 4;
			if (fl & 0x200) size = (uint32_t)rd(r, 4), r += 4;
			r += 4 * (!!(fl & 0x400) + !!(fl & 0x800));
			if (!dur || !size || !add(&c.dur, dur) || !add(&c.size, size)) return fail(&c, &b, chunks);
			c.total += dur, len += size;
		}
		if (!n) continue;
		if (off < (m - p) + ms || off + len > sizes[i] || !add(&c.per, n)) return fail(&c, &b, chunks);
		chunks[c.chunks++] = (TTFragChunk){ i, off, len, 0 };
	}
	if (!c.chunks) return fail(&c, &b, chunks);

	put(&b, "\0\0\0\x18" "ftypisom" "\0\0\2\0" "isommp41", 24);
	if (!copy(&b, moov, moovLen, mh, &c)) return fail(&c, &b, chunks);
	unsigned long long payload = 0;
	for (unsigned k = 0; k < c.chunks; k++) payload += (unsigned long long)chunks[k].len;
	long long out = b.len + 8;
	if (out + payload > 0xFFFFFFFFULL) return fail(&c, &b, chunks);
	put32(&b, (uint32_t)(payload + 8)), put(&b, "mdat", 4);
	if (b.bad) return fail(&c, &b, chunks);
	for (unsigned k = 0; k < c.chunks; k++) wr(b.p + c.stco + 4LL * k, (uint64_t)out, 4), chunks[k].out = out, out += chunks[k].len;

	TTFrag *f = calloc(1, sizeof *f);
	if (!f) return fail(&c, &b, chunks);
	free(c.dur.v), free(c.size.v), free(c.per.v);
	f->head = b.p, f->headLen = b.len, f->length = out, f->count = c.chunks, f->chunks = chunks;
	return f;
}

void TTFragFree(TTFrag *f) {
	if (!f) return;
	free(f->head), free(f->chunks), free(f);
}

long long TTFragLength(const TTFrag *f) { return f->length; }
long long TTFragHeaderLength(const TTFrag *f) { return f->headLen; }
unsigned TTFragCount(const TTFrag *f) { return f->count; }
const TTFragChunk *TTFragChunks(const TTFrag *f) { return f->chunks; }

void TTFragRead(const TTFrag *f, const uint8_t *src, const long long *starts, long long from, uint8_t *dst, long long count) {
	while (count > 0) {
		long long n;
		if (from < f->headLen) {
			n = f->headLen - from < count ? f->headLen - from : count;
			memcpy(dst, f->head + from, (size_t)n);
		} else {
			unsigned lo = 0, hi = f->count;
			while (hi - lo > 1) {
				unsigned mid = (lo + hi) / 2;
				if (f->chunks[mid].out <= from) lo = mid;
				else hi = mid;
			}
			const TTFragChunk *c = &f->chunks[lo];
			long long k = from - c->out;
			n = c->len - k < count ? c->len - k : count;
			if (n <= 0) return;
			memcpy(dst, src + starts[c->part] + c->skip + k, (size_t)n);
		}
		dst += n, from += n, count -= n;
	}
}

int TTFragSave(const TTFrag *f, const uint8_t *src, const long long *starts, const char *path) {
	char tmp[1024];
	snprintf(tmp, sizeof tmp, "%s.part", path);
	FILE *o = fopen(tmp, "wb");
	if (!o) return 0;
	int ok = fwrite(f->head, 1, (size_t)f->headLen, o) == (size_t)f->headLen;
	for (unsigned k = 0; ok && k < f->count; k++) ok = fwrite(src + starts[f->chunks[k].part] + f->chunks[k].skip, 1, (size_t)f->chunks[k].len, o) == (size_t)f->chunks[k].len;
	ok = !fclose(o) && ok && !rename(tmp, path);
	if (!ok) remove(tmp);
	return ok;
}
