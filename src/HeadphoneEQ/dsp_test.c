#include "DSP.c"
#include <assert.h>

static const char *kHD800S = "Preamp: -6.2 dB\r\n"
                             "Filter 1: ON LSC Fc 105 Hz Gain 6.6 dB Q 0.70\r\n"
                             "Filter 2: ON PK Fc 142 Hz Gain -2.3 dB Q 0.30\r\n"
                             "Filter 3: ON PK Fc 1959 Hz Gain 2.5 dB Q 0.88\r\n"
                             "Filter 4: ON PK Fc 5679 Hz Gain -4.4 dB Q 4.36\r\n"
                             "Filter 5: ON PK Fc 212 Hz Gain -0.5 dB Q 2.36\r\n"
                             "Filter 6: ON HSC Fc 10000 Hz Gain -4.3 dB Q 0.70\r\n"
                             "Filter 7: ON PK Fc 1043 Hz Gain -1.0 dB Q 2.89\r\n"
                             "Filter 8: ON PK Fc 1445 Hz Gain 1.0 dB Q 3.43\r\n"
                             "Filter 9: ON PK Fc 2640 Hz Gain -0.9 dB Q 4.01\r\n"
                             "Filter 10: ON PK Fc 3421 Hz Gain 1.3 dB Q 5.47\r\n";

static HEDSP one(int type, double fc, double gain, double q, double rate) {
	HEProfile p = { .n = 1, .f = { { type, fc, gain, q } } };
	HEDSP d;
	HEDSPSet(&d, &p, rate, 2);
	return d;
}

static double sine(HEDSP *d, double hz) {
	enum { N = 96000 };
	static float l[N], r[N];
	for (int i = 0; i < N; i++) l[i] = r[i] = 0.1f * sinf(2 * M_PI * hz * i / d->rate);
	float *p[2] = { l, r };
	memset(d->z, 0, sizeof d->z);
	for (int i = 0; i < N; i += 512) HEDSPRun(d, (float *[]){ p[0] + i, p[1] + i }, 1, 512);
	float top = 0;
	for (int i = N / 2; i < N; i++) top = fmaxf(top, fabsf(r[i]));
	return 20 * log10(top / 0.1);
}

int main(void) {
	HEProfile p;
	assert(HEParse(kHD800S, &p) == 10);
	assert(p.preamp == -6.2 && p.f[0].type == HELowShelf && p.f[0].fc == 105 && p.f[0].gain == 6.6 && p.f[0].q == 0.7);
	assert(p.f[5].type == HEHighShelf && p.f[5].fc == 10000 && p.f[9].type == HEPeak && p.f[9].q == 5.47);

	assert(HEParse("Preamp: -3 dB\nFilter: ON PK Fc 1000 Hz Gain 3 dB Q 1.41\nFilter 2: OFF PK Fc 50 Hz Gain 9 dB Q 1\nFilter 3: ON HS Fc 8000 Hz Gain -2 dB\n", &p) == 2);
	assert(p.preamp == -3 && p.f[0].fc == 1000 && p.f[1].type == HEHighShelf && fabs(p.f[1].q - M_SQRT1_2) < 1e-12);
	assert(HEParse("GraphicEQ: 20 -3.1; 21 -3.0\n", &p) == -1);
	assert(HEParse("", &p) == -1);

	for (int r = 0; r < 3; r++) {
		double rate = (double[]){ 44100, 48000, 96000 }[r];
		HEDSP d = one(HEPeak, 1000, 6, 1.41, rate);
		assert(fabs(HEResponse(&d, 1000) - 6) < 1e-9 && fabs(HEResponse(&d, 20)) < 0.01 && fabs(HEResponse(&d, 20000)) < 0.1);
		d = one(HELowShelf, 105, 6.6, 0.7, rate);
		assert(fabs(HEResponse(&d, 1) - 6.6) < 0.01 && fabs(HEResponse(&d, 105) - 3.3) < 1e-9 && fabs(HEResponse(&d, 10000)) < 0.01);
		d = one(HEHighShelf, 10000, -4.3, 0.7, rate);
		assert(fabs(HEResponse(&d, rate / 2 - 1) + 4.3) < 0.3 && fabs(HEResponse(&d, 10000) + 2.15) < 1e-9 && fabs(HEResponse(&d, 100)) < 0.01);
	}

	HEParse(kHD800S, &p);
	HEDSP d;
	HEDSPSet(&d, &p, 44100, 2);
	assert(d.n == 10);
	for (double hz = 50; hz < 16000; hz *= 1.7) {
		double want = HEResponse(&d, hz), got = sine(&d, hz);
		assert(fabs(want - got) < 0.05);
	}
	double top = -99;
	for (double hz = 20; hz < 20000; hz *= 1.01) top = fmax(top, HEResponse(&d, hz));
	assert(top < 0.5);

	p.f[0].fc = 30000;
	HEDSPSet(&d, &p, 44100, 2);
	assert(d.n == 9);

	printf("ok: 10 filters parsed, PK/LSC/HSC hit their gains at 44.1/48/96 kHz, HD 800 S curve tops out at %+.2f dB after preamp\n", top);
	return 0;
}
