#include "RLDuet.h"
#include <float.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

enum { kMinLines = 8, kMinMinor = 3, kIters = 20 };
static const float kMargin = 0.1f, kBoth = 0.15f, kSwitch = 0.05f, kMaxCos = 0.6f, kMinShare = 0.2f, kMaxLine = 8;

size_t RLFbankFrames(size_t n) { return n < RL_FB_WIN ? 0 : 1 + (n - RL_FB_WIN) / RL_FB_HOP; }

static void RLFFT(float *re, float *im, unsigned n) {
	for (unsigned i = 1, j = 0; i < n; i++) {
		unsigned bit = n >> 1;
		for (; j & bit; bit >>= 1) j ^= bit;
		j ^= bit;
		if (i < j) {
			float t = re[i]; re[i] = re[j]; re[j] = t;
			t = im[i]; im[i] = im[j]; im[j] = t;
		}
	}
	for (unsigned len = 2; len <= n; len <<= 1) {
		double a = -2 * M_PI / len;
		for (unsigned i = 0; i < n; i += len)
			for (unsigned k = 0; k < len / 2; k++) {
				float wr = (float)cos(a * k), wi = (float)sin(a * k);
				unsigned p = i + k, q = p + len / 2;
				float xr = re[q] * wr - im[q] * wi, xi = re[q] * wi + im[q] * wr;
				re[q] = re[p] - xr, im[q] = im[p] - xi;
				re[p] += xr, im[p] += xi;
			}
	}
}

static double RLMel(double hz) { return 1127 * log(1 + hz / 700); }

void RLFbank(const float *x, size_t n, float *out) {
	enum { kHalf = RL_FB_FFT / 2 };
	float (*bank)[kHalf] = malloc(sizeof(float[RL_FB_BINS][kHalf])), win[RL_FB_WIN];
	double lo = RLMel(20), hi = RLMel(RL_SPK_RATE / 2.0), delta = (hi - lo) / (RL_FB_BINS + 1);
	for (unsigned i = 0; i < RL_FB_WIN; i++) win[i] = (float)(0.54 - 0.46 * cos(2 * M_PI * i / (RL_FB_WIN - 1)));
	for (unsigned b = 0; b < RL_FB_BINS; b++)
		for (unsigned k = 0; k < kHalf; k++) {
			double m = RLMel(k * (double)RL_SPK_RATE / RL_FB_FFT), l = lo + b * delta, c = l + delta, r = c + delta;
			double w = fmin((m - l) / (c - l), (r - m) / (r - c));
			bank[b][k] = w > 0 ? (float)w : 0;
		}
	size_t frames = RLFbankFrames(n);
	for (size_t f = 0; f < frames; f++) {
		float re[RL_FB_FFT] = { 0 }, im[RL_FB_FFT] = { 0 };
		const float *s = x + f * RL_FB_HOP;
		double mean = 0;
		for (unsigned i = 0; i < RL_FB_WIN; i++) mean += s[i] * 32768.0;
		mean /= RL_FB_WIN;
		for (unsigned i = 0; i < RL_FB_WIN; i++) re[i] = (float)(s[i] * 32768.0 - mean);
		for (unsigned i = RL_FB_WIN - 1; i > 0; i--) re[i] -= 0.97f * re[i - 1];
		re[0] -= 0.97f * re[0];
		for (unsigned i = 0; i < RL_FB_WIN; i++) re[i] *= win[i];
		RLFFT(re, im, RL_FB_FFT);
		float power[kHalf];
		for (unsigned k = 0; k < kHalf; k++) power[k] = re[k] * re[k] + im[k] * im[k];
		for (unsigned b = 0; b < RL_FB_BINS; b++) {
			double e = 0;
			for (unsigned k = 0; k < kHalf; k++) e += bank[b][k] * power[k];
			out[f * RL_FB_BINS + b] = logf(fmaxf((float)e, FLT_EPSILON));
		}
	}
	free(bank);
}

static float RLDot(const float *a, const float *b) {
	float s = 0;
	for (unsigned i = 0; i < RL_SPK_DIM; i++) s += a[i] * b[i];
	return s;
}

static void RLNorm(float *v) {
	float s = sqrtf(RLDot(v, v));
	if (s > 0)
		for (unsigned i = 0; i < RL_SPK_DIM; i++) v[i] /= s;
}

static void RLLink(const float *x, size_t n, int ward, unsigned char *g) {
	float *m = malloc(n * n * sizeof(float));
	size_t *size = malloc(n * sizeof(size_t)), *owner = malloc(n * sizeof(size_t));
	unsigned char *alive = malloc(n);
	for (size_t i = 0; i < n; i++) {
		size[i] = 1, owner[i] = i, alive[i] = 1;
		for (size_t j = 0; j < n; j++) {
			float dot = RLDot(x + i * RL_SPK_DIM, x + j * RL_SPK_DIM);
			m[i * n + j] = ward ? 2 * dot - 2 : dot;
		}
	}
	for (size_t left = n; left > 2; left--) {
		size_t a = 0, b = 0;
		float best = -INFINITY;
		for (size_t i = 0; i < n; i++)
			for (size_t j = i + 1; alive[i] && j < n; j++)
				if (alive[j] && m[i * n + j] > best) best = m[i * n + j], a = i, b = j;
		for (size_t k = 0; k < n; k++) {
			if (!alive[k] || k == a || k == b) continue;
			float na = size[a], nb = size[b], nk = size[k];
			m[a * n + k] = m[k * n + a] = ward ? ((na + nk) * m[a * n + k] + (nb + nk) * m[b * n + k] - nk * m[a * n + b]) / (na + nb + nk)
			                                   : (na * m[a * n + k] + nb * m[b * n + k]) / (na + nb);
		}
		size[a] += size[b], alive[b] = 0;
		for (size_t i = 0; i < n; i++)
			if (owner[i] == b) owner[i] = a;
	}
	size_t first = owner[0];
	for (size_t i = 0; i < n; i++) g[i] = owner[i] != first;
	free(m), free(size), free(owner), free(alive);
}

static void RLViterbi(const float *sc, size_t n, unsigned char *g) {
	float cost[2] = { 0, 0 };
	unsigned char *back = malloc(n * 2);
	for (size_t i = 0; i < n; i++) {
		float em[2] = { sc[i], -sc[i] }, next[2];
		for (int k = 0; k < 2; k++) {
			float stay = cost[k], move = cost[1 - k] + kSwitch;
			back[i * 2 + k] = i && move < stay ? 1 - k : k;
			next[k] = (i ? fminf(stay, move) : 0) + em[k];
		}
		cost[0] = next[0], cost[1] = next[1];
	}
	g[n - 1] = cost[1] < cost[0];
	for (size_t i = n - 1; i > 0; i--) g[i - 1] = back[i * 2 + g[i]];
	free(back);
}

static int RLCentroids(const float *x, size_t n, const unsigned char *g, const unsigned char *conf, float *c) {
	size_t all[2] = { 0, 0 }, sure[2] = { 0, 0 };
	for (size_t i = 0; i < n; i++) all[g[i]]++, sure[g[i]] += conf[i];
	if (!all[0] || !all[1]) return 0;
	memset(c, 0, 2 * RL_SPK_DIM * sizeof(float));
	for (size_t i = 0; i < n; i++)
		if (conf[i] || !sure[g[i]])
			for (unsigned d = 0; d < RL_SPK_DIM; d++) c[g[i] * RL_SPK_DIM + d] += x[i * RL_SPK_DIM + d];
	RLNorm(c), RLNorm(c + RL_SPK_DIM);
	return 1;
}

int RLDuetSplit(const float *emb, const float *time, size_t windows, const double *start, const double *end, size_t lines, unsigned char *side, float *cos) {
	size_t cap = lines ? lines : 1, *at = malloc(cap * sizeof(size_t)), n = 0;
	float *x = calloc(cap * RL_SPK_DIM, sizeof(float)), *sc = calloc(cap * 2, sizeof(float)), c[2 * RL_SPK_DIM];
	unsigned char *g = calloc(cap, 1), *g2 = calloc(cap * 2, 1), *conf = calloc(cap * 2, 1);
	for (size_t i = 0; i < lines; i++) {
		double s = start[i], e = end[i] > s + 0.3 ? end[i] : s + 3;
		if (e > s + kMaxLine) e = s + kMaxLine;
		float *v = x + n * RL_SPK_DIM;
		size_t k = 0;
		for (size_t w = 0; w < windows; w++)
			if (time[w] >= s && time[w] < e) {
				for (unsigned d = 0; d < RL_SPK_DIM; d++) v[d] += emb[w * RL_SPK_DIM + d];
				k++;
			}
		if (!k) continue;
		RLNorm(v);
		at[n++] = i;
	}
	int ok = 0;
	*cos = 1;
	for (int ward = 0; ward < 2 && n >= kMinLines; ward++) {
		unsigned char *tg = g2 + n, *tc = conf + n;
		float *ts = sc + n, tcos = 1;
		memset(tc, 1, n);
		RLLink(x, n, ward, tg);
		for (int it = 0; it < kIters && RLCentroids(x, n, tg, tc, c); it++) {
			int same = 1;
			for (size_t i = 0; i < n; i++) ts[i] = RLDot(x + i * RL_SPK_DIM, c + RL_SPK_DIM) - RLDot(x + i * RL_SPK_DIM, c);
			RLViterbi(ts, n, g2);
			for (size_t i = 0; i < n; i++) {
				unsigned char cf = fabsf(ts[i]) > kMargin;
				same &= g2[i] == tg[i] && cf == tc[i];
				tg[i] = g2[i], tc[i] = cf;
			}
			if (same) break;
		}
		size_t ones = 0;
		for (size_t i = 0; i < n; i++) ones += tg[i];
		size_t minor = ones < n - ones ? ones : n - ones;
		if (RLCentroids(x, n, tg, tc, c)) {
			tcos = RLDot(c, c + RL_SPK_DIM);
			for (size_t i = 0; i < n; i++) ts[i] = RLDot(x + i * RL_SPK_DIM, c + RL_SPK_DIM) - RLDot(x + i * RL_SPK_DIM, c);
		}
		int valid = minor >= kMinMinor && minor >= kMinShare * n;
		if (ward && (valid < ok || (valid == ok && tcos >= *cos))) continue;
		ok = valid, *cos = tcos;
		memcpy(g, tg, n), memcpy(sc, ts, n * sizeof(float));
	}
	ok = ok && *cos < kMaxCos;
	memset(side, 0, lines);
	if (ok) {
		int first = -1;
		unsigned char prev = 0;
		for (size_t i = 0, j = 0; i < lines; i++) {
			if (j >= n || at[j] != i) {
				side[i] = prev;
				continue;
			}
			int k = g[j];
			float s = sc[j++];
			if (fabsf(s) < kBoth) {
				side[i] = prev = 0;
				continue;
			}
			if (first < 0) first = k;
			side[i] = prev = k != first;
		}
	}
	free(x), free(sc), free(at), free(g), free(g2), free(conf);
	return ok;
}
