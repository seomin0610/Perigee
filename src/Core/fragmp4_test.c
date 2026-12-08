#include "FragMP4.c"
#include <assert.h>

static void md5(const char *path, char *out) {
	char cmd[2048];
	snprintf(cmd, sizeof cmd, "ffmpeg -v error -i '%s' -f md5 - 2>&1", path);
	FILE *p = popen(cmd, "r");
	assert(p && fgets(out, 128, p));
	pclose(p);
}

int main(int argc, char **argv) {
	assert(argc == 3);
	FILE *f = fopen(argv[1], "rb");
	assert(f);
	fseek(f, 0, SEEK_END);
	long long len = ftell(f);
	rewind(f);
	uint8_t *src = malloc(len);
	assert(fread(src, 1, len, f) == (size_t)len);
	fclose(f);

	long long starts[4096], sizes[4096], lens[4096];
	const uint8_t *heads[4096];
	unsigned n = 0;
	for (long long at = 0; at < len;) {
		long long s = rd(src + at, 4);
		if (!memcmp(src + at + 4, "moof", 4) || !n) starts[n++] = at;
		at += s;
	}
	for (unsigned i = 0; i < n; i++) {
		sizes[i] = (i + 1 < n ? starts[i + 1] : len) - starts[i];
		lens[i] = i && sizes[i] > 4096 ? 4096 : sizes[i];
		heads[i] = src + starts[i];
	}
	TTFrag *m = TTFragNew(n, sizes, heads, lens);
	assert(m);
	assert(TTFragSave(m, src, starts, argv[2]));

	f = fopen(argv[2], "rb");
	uint8_t *out = malloc(TTFragLength(m)), *got = malloc(1 << 20);
	assert(fread(out, 1, TTFragLength(m), f) == (size_t)TTFragLength(m));
	fclose(f);
	srand(1);
	for (int k = 0; k < 2000; k++) {
		long long from = rand() % TTFragLength(m), count = 1 + rand() % (1 << 20);
		if (from + count > TTFragLength(m)) count = TTFragLength(m) - from;
		TTFragRead(m, src, starts, from, got, count);
		assert(!memcmp(got, out + from, count));
	}

	uint8_t bad[64] = { 0 };
	const uint8_t *badHeads[2] = { src, bad };
	long long badLens[2] = { sizes[0], 64 }, badSizes[2] = { sizes[0], 100000 };
	assert(!TTFragNew(2, badSizes, badHeads, badLens));

	char a[128], b[128];
	md5(argv[1], a);
	md5(argv[2], b);
	printf("%u parts, header %lld, %s", n, TTFragHeaderLength(m), a);
	assert(!strcmp(a, b));
	TTFragFree(m);
	return 0;
}
