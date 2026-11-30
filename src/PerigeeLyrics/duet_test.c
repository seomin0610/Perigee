#include "src/RLDuet.c"
#include <assert.h>
#include <stdio.h>

static float frand(unsigned *s) {
	*s = *s * 1103515245u + 12345u;
	return ((*s >> 8) & 0xFFFF) / 32768.0f - 1;
}

static void voice(float *v, const float *base, float noise, unsigned *seed) {
	for (unsigned d = 0; d < RL_SPK_DIM; d++) v[d] = base[d] + noise * frand(seed);
	RLNorm(v);
}

static int run(const char *who, size_t lines, unsigned char *side, float *cos) {
	enum { kPer = 3 };
	static float emb[200 * kPer * RL_SPK_DIM], time[200 * kPer], a[RL_SPK_DIM], b[RL_SPK_DIM], a2[RL_SPK_DIM], mix[RL_SPK_DIM];
	double start[200] = { 0 }, end[200] = { 0 };
	unsigned seed = 7;
	for (unsigned d = 0; d < RL_SPK_DIM; d++) a[d] = frand(&seed), b[d] = frand(&seed), a2[d] = a[d] + 0.6f * frand(&seed);
	RLNorm(a), RLNorm(b), RLNorm(a2);
	for (unsigned d = 0; d < RL_SPK_DIM; d++) mix[d] = a[d] + b[d];
	RLNorm(mix);
	size_t w = 0;
	for (size_t i = 0; i < lines; i++) {
		start[i] = i * 3.0, end[i] = i * 3.0 + 3;
		if (who[i] == '.') continue;
		const float *base = who[i] == 'A' ? a : who[i] == 'a' ? a2 : who[i] == 'B' ? b : mix;
		for (int k = 0; k < kPer; k++, w++) {
			voice(emb + w * RL_SPK_DIM, base, 0.12f, &seed);
			time[w] = (float)(start[i] + 0.5 + k);
		}
	}
	return RLDuetSplit(emb, time, w, start, end, lines, side, cos);
}

static void expect(const char *who, const char *want) {
	unsigned char side[200];
	float cos;
	size_t n = strlen(who);
	int ok = run(who, n, side, &cos);
	char got[201];
	for (size_t i = 0; i < n; i++) got[i] = ok ? '0' + side[i] : '-';
	got[n] = 0;
	printf("%s\n%s cos %.2f\n", who, got, cos);
	assert(!strcmp(got, want));
}

int main(void) {
	float x[RL_SPK_RATE * 2], fb[RL_SPK_FRAMES * RL_FB_BINS];
	for (int i = 0; i < RL_SPK_RATE * 2; i++) x[i] = 0.1f * sinf(2 * M_PI * 1000 * i / RL_SPK_RATE);
	assert(RLFbankFrames(RL_SPK_RATE * 2) == RL_SPK_FRAMES);
	RLFbank(x, RL_SPK_RATE * 2, fb);
	int peak = 0;
	for (int b = 1; b < RL_FB_BINS; b++)
		if (fb[100 * RL_FB_BINS + b] > fb[100 * RL_FB_BINS + peak]) peak = b;
	double mel = 1127 * log(1 + 1000 / 700.0), lo = 1127 * log(1 + 20 / 700.0), hi = 1127 * log(1 + 8000 / 700.0);
	int want = (int)lround((mel - lo) / ((hi - lo) / (RL_FB_BINS + 1))) - 1;
	printf("1 kHz peak bin %d (want %d)\n", peak, want);
	assert(abs(peak - want) <= 1);

	expect("AAAAAAAAaaaaaaaBBBBBBBBBAAAABBBB", "00000000000000011111111100001111");
	expect("BBBBBAAAAAAAABBBBBAAAA..AAMMMMBB", "00000111111110000011111111000000");
	expect("AAAAAAAAAAaaaaaaaaaaAAAAAaaaaa", "------------------------------");
	expect("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAB", "------------------------------");
	puts("ok");
	return 0;
}
