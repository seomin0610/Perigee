#include "Analyze.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct { double b0, b1, b2, a1, a2, z1, z2; } HTBiquad;

enum { HTLowPass, HTBandPass, HTHighPass };

static HTBiquad HTFilter(int type, double fc, double q, double rate) {
	double w = 2 * M_PI * fc / rate, alpha = sin(w) / (2 * q), c = cos(w), a0 = 1 + alpha;
	HTBiquad f = { 0 };
	if (type == HTLowPass) {
		f.b0 = f.b2 = (1 - c) / 2 / a0;
		f.b1 = (1 - c) / a0;
	} else if (type == HTHighPass) {
		f.b0 = f.b2 = (1 + c) / 2 / a0;
		f.b1 = -(1 + c) / a0;
	} else {
		f.b0 = alpha / a0;
		f.b2 = -alpha / a0;
	}
	f.a1 = -2 * c / a0;
	f.a2 = (1 - alpha) / a0;
	return f;
}

static double HTRun(HTBiquad *f, double x) {
	double y = f->b0 * x + f->z1;
	f->z1 = f->b1 * x - f->a1 * y + f->z2;
	f->z2 = f->b2 * x - f->a2 * y;
	return y;
}

static int HTCompare(const void *a, const void *b) {
	float x = *(const float *)a, y = *(const float *)b;
	return (x > y) - (x < y);
}

static float HTPercentile(const float *v, size_t n, double p) {
	float *c = malloc(n * sizeof *c);
	memcpy(c, v, n * sizeof *c);
	qsort(c, n, sizeof *c, HTCompare);
	float r = c[(size_t)(p * (n - 1))];
	free(c);
	return r;
}

static void HTOnsets(const float *amp, size_t n, float *out) {
	float ref = HTPercentile(amp, n, 0.95) + 1e-9f;
	float *c = malloc(n * sizeof *c);
	for (size_t i = 0; i < n; i++) c[i] = log1pf(10 * amp[i] / ref);
	for (size_t i = 0; i < n; i++) out[i] = i < 2 ? 0 : fmaxf(0, c[i] - c[i - 2]);
	free(c);
}

static size_t HTPeaks(const float *o, size_t n, size_t *at, float *strength) {
	float ref = HTPercentile(o, n, 0.99);
	if (ref <= 0) return 0;
	size_t count = 0;
	long last = -100;
	for (long i = 0; i < (long)n; i++) {
		float v = o[i] / ref;
		if (v < 0.2f || (i - last < 8 && o[i] <= o[last])) continue;
		int peak = 1;
		for (long j = i - 4; j <= i + 4 && peak; j++)
			if (j >= 0 && j < (long)n && j != i && (o[j] > o[i] || (j < i && o[j] == o[i]))) peak = 0;
		if (!peak) continue;
		double sum = 0;
		int m = 0;
		for (long j = i - 24; j <= i + 8; j++)
			if (j >= 0 && j < (long)n) sum += o[j], m++;
		if (v < sum / m / ref + 0.15) continue;
		if (i - last < 8) count--;
		at[count] = i;
		strength[count++] = fminf(1, v);
		last = i;
	}
	return count;
}

static void HTSmooth(float *e, size_t n, float *tmp) {
	for (size_t f = 0; f < n; f++) tmp[f] = sqrtf((e[f ? f - 1 : f] + e[f] + e[f + 1 < n ? f + 1 : f]) / 3);
	memcpy(e, tmp, n * sizeof *e);
}

// A kick landing on a held bass note barely lifts the low band's total, and a bass note change lifts it fully: per-bin rises (46 ms window, 30–200 Hz) catch the kick sweeping through bins the bass isn't in.
static void HTFlux(const float *pcm, size_t n, size_t frames, size_t hop, double rate, float *all, float *body) {
	size_t N = (size_t)lround(rate * 0.0465), k0 = (size_t)ceil(30 * N / rate), kb = (size_t)ceil(80 * N / rate), K = (size_t)floor(200 * N / rate) - k0 + 1;
	float *tab = malloc(K * N * 2 * sizeof(float)), *m = malloc(frames * K * sizeof(float)), *top = malloc(frames * sizeof(float));
	for (size_t k = 0; k < K; k++)
		for (size_t j = 0; j < N; j++) {
			double w = 0.5 - 0.5 * cos(2 * M_PI * j / N), a = 2 * M_PI * (k0 + k) * j / N;
			tab[(k * N + j) * 2] = w * cos(a);
			tab[(k * N + j) * 2 + 1] = w * sin(a);
		}
	for (size_t f = 0; f < frames; f++) {
		long s = (long)(f * hop + hop / 2) - (long)(N / 2);
		size_t j0 = s < 0 ? (size_t)-s : 0, j1 = (long)n - s < (long)N ? (size_t)((long)n - s) : N;
		top[f] = 0;
		for (size_t k = 0; k < K; k++) {
			const float *t = tab + k * N * 2;
			double re = 0, im = 0;
			for (size_t j = j0; j < j1; j++) re += pcm[s + (long)j] * t[2 * j], im += pcm[s + (long)j] * t[2 * j + 1];
			m[f * K + k] = sqrt(re * re + im * im);
			top[f] = fmaxf(top[f], m[f * K + k]);
		}
	}
	float ref = HTPercentile(top, frames, 0.95) + 1e-9f;
	for (size_t i = 0; i < frames * K; i++) m[i] = log1pf(10 * m[i] / ref);
	for (size_t f = 0; f < frames; f++) {
		all[f] = body[f] = 0;
		for (size_t k = 0; f >= 2 && k < K; k++) {
			float d = fmaxf(0, m[f * K + k] - m[(f - 2) * K + k]);
			all[f] += d;
			if (k0 + k >= kb) body[f] += d;
		}
	}
	free(tab), free(m), free(top);
}

// Guitar strums and sung syllables hit the snare band as hard as claps do, but their spectrum has harmonic peaks where a clap or snare is noise: 1–8 kHz flatness, best of 4 windows around the onset.
static void HTNoise(const float *pcm, size_t n, size_t hop, double rate, const size_t *at, size_t count, float *out) {
	size_t N = (size_t)lround(rate * 0.0232), k0 = (size_t)ceil(1000 * N / rate), K = (size_t)fmin(floor(8000 * N / rate), N / 2 - 1) - k0 + 1;
	float *tab = malloc(K * N * 2 * sizeof(float));
	for (size_t k = 0; k < K; k++)
		for (size_t j = 0; j < N; j++) {
			double w = 0.5 - 0.5 * cos(2 * M_PI * j / N), a = 2 * M_PI * (k0 + k) * j / N;
			tab[(k * N + j) * 2] = w * cos(a);
			tab[(k * N + j) * 2 + 1] = w * sin(a);
		}
	for (size_t i = 0; i < count; i++) {
		double best = -1;
		out[i] = 1;
		for (long d = -1; d <= 2; d++) {
			long s = (long)(at[i] * hop + hop / 2) + d * (long)hop - (long)(N / 2);
			if (s < 0 || s + (long)N > (long)n) continue;
			double e = 0, lg = 0, sum = 0;
			for (size_t k = 0; k < K; k++) {
				const float *t = tab + k * N * 2;
				double re = 0, im = 0;
				for (size_t j = 0; j < N; j++) re += pcm[s + (long)j] * t[2 * j], im += pcm[s + (long)j] * t[2 * j + 1];
				double m = sqrt(re * re + im * im);
				e += m * m, lg += log(m + 1e-9), sum += m;
			}
			if (e > best) best = e, out[i] = exp(lg / K) / (sum / K + 1e-12);
		}
	}
	free(tab);
}

HTResult HTAnalyze(const float *pcm, size_t n, double rate) {
	HTResult r = { 0 };
	size_t hop = (size_t)lround(rate / 86), frames = n / hop;
	if (frames < 64) return r;
	float *low = malloc(frames * sizeof(float)), *high = malloc(frames * sizeof(float)), *hat = malloc(frames * sizeof(float));
	float *ol = malloc(frames * sizeof(float)), *oh = malloc(frames * sizeof(float)), *body = malloc(frames * sizeof(float));
	HTBiquad l1 = HTFilter(HTLowPass, 150, 0.707, rate), l2 = l1, h = HTFilter(HTBandPass, 2500, 0.8, rate);
	HTBiquad c1 = HTFilter(HTHighPass, fmin(6000, rate * 0.3), 0.707, rate), c2 = c1;
	for (size_t f = 0; f < frames; f++) {
		double el = 0, eh = 0, ec = 0;
		for (size_t k = 0; k < hop; k++) {
			double x = pcm[f * hop + k], y = HTRun(&l2, HTRun(&l1, x)), z = HTRun(&h, x), v = HTRun(&c2, HTRun(&c1, x));
			el += y * y;
			eh += z * z;
			ec += v * v;
		}
		low[f] = el / hop;
		high[f] = sqrt(eh / hop);
		hat[f] = sqrt(ec / hop);
	}

	HTSmooth(low, frames, ol);
	HTFlux(pcm, n, frames, hop, rate, ol, body);
	HTOnsets(high, frames, oh);
	size_t *ka = malloc(frames * sizeof(size_t)), *sa = malloc(frames * sizeof(size_t));
	float *ks = malloc(frames * sizeof(float)), *ss = malloc(frames * sizeof(float));
	size_t kn = HTPeaks(ol, frames, ka, ks), sn = 0;
	size_t all = HTPeaks(oh, frames, sa, ss);
	HTNoise(pcm, n, hop, rate, sa, all, oh);
	for (size_t i = 0; i < all; i++) {
		float s = ss[i] * fminf(1, fmaxf(0, (oh[i] - 0.4f) / 0.15f));
		if (hat[sa[i]] < 2 * high[sa[i]] && s >= 0.2f) sa[sn] = sa[i], ss[sn++] = s;
	}
	// The same kick mixed quieter (nothing ≥ 0.7 from 0.5 s before to 1.5 s after) is lifted to loud-part strength; sub-only swells are not kicks here, and rises at the detection floor (< 0.3) are as often a guitar or voice low end
	for (size_t i = 0, j = 0, m = 0; i < kn; i++) {
		while (ka[j] + 43 < ka[i]) j++;
		if (m < i) m = i;
		while (m + 1 < kn && ka[m + 1] <= ka[i] + 129) m++;
		float top = 0;
		for (size_t q = j; q <= m; q++)
			if (2 * body[ka[q]] >= ol[ka[q]]) top = fmaxf(top, ks[q]);
		oh[i] = top < 0.7f && ks[i] >= 0.3f && 2 * body[ka[i]] >= ol[ka[i]] ? fmaxf(ks[i], 0.6f + 0.4f * ks[i]) : ks[i];
	}
	memcpy(ks, oh, kn * sizeof(float));
	r.taps = malloc((kn + sn + 1) * sizeof(HTTap));
	for (size_t i = 0, j = 0; i < kn || j < sn;) {
		if (j < sn && i < kn && sa[j] + 3 >= ka[i] && sa[j] <= ka[i] + 2) {
			if (ks[i] < 0.3f && ss[j] > ks[i]) {
				i++;
				continue;
			}
			ks[i] = fmaxf(ks[i], ss[j]);
			j++;
		} else if (j < sn && (i == kn || sa[j] < ka[i])) {
			size_t f = sa[j];
			r.taps[r.count++] = (HTTap){ (float)(f * hop / rate), ss[j], 0.45f + 0.45f * (high[f] + hat[f]) / (low[f] + high[f] + hat[f] + 1e-9f), HTSnare };
			j++;
		} else {
			size_t f = ka[i];
			r.taps[r.count++] = (HTTap){ (float)(f * hop / rate), ks[i], 0.15f + 0.35f * (high[f] + hat[f]) / (low[f] + high[f] + hat[f] + 1e-9f), HTKick };
			i++;
		}
	}

	for (size_t f = 0; f < frames; f++) ol[f] = 20 * log10f(low[f] + 1e-9f);
	float lo = HTPercentile(ol, frames, 0.3), hi = HTPercentile(ol, frames, 0.98);
	r.slot = 4.0 * hop / rate;
	r.slots = frames / 4;
	r.levels = malloc((r.slots + 1) * sizeof(float));
	for (size_t s = 0; s < r.slots; s++) {
		float sum = 0;
		for (size_t f = s * 4; f < s * 4 + 4; f++) sum += fminf(1, fmaxf(0, (ol[f] - lo) / fmaxf(hi - lo, 1)));
		float v = sum / 4 < 0.5f ? 0 : (sum / 4 - 0.5f) * 2;
		float decay = s ? r.levels[s - 1] * 0.6f : 0;
		r.levels[s] = fmaxf(v, decay < 0.02f ? 0 : decay);
	}
	free(body), free(low), free(high), free(hat), free(ol), free(oh), free(ka), free(sa), free(ks), free(ss);
	return r;
}
