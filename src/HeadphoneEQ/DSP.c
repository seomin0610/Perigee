#define _GNU_SOURCE
#include "DSP.h"
#include <ctype.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>

static const char *HEAfter(const char *line, const char *word) {
	size_t n = strlen(word);
	for (const char *s = line; (s = strcasestr(s, word)); s += n)
		if ((s == line || isspace((unsigned char)s[-1])) && isspace((unsigned char)s[n])) return s + n;
	return NULL;
}

static int HENumber(const char *line, const char *word, double *v) {
	const char *s = HEAfter(line, word);
	char *end;
	if (!s) return 0;
	*v = strtod(s, &end);
	return end != s;
}

// Equalizer APO / AutoEq / squig.link: "Preamp: -4.7 dB", "Filter 1: ON PK Fc 105 Hz Gain 6.6 dB Q 0.70"
int HEParse(const char *text, HEProfile *out) {
	memset(out, 0, sizeof *out);
	int found = 0;
	while (*text) {
		size_t len = strcspn(text, "\r\n");
		char line[256];
		snprintf(line, sizeof line, "%.*s", (int)(len < sizeof line - 1 ? len : sizeof line - 1), text);
		text += len + strspn(text + len, "\r\n");
		double v;
		if (!strncasecmp(line, "Preamp:", 7)) {
			if (sscanf(line + 7, "%lf", &v) == 1) out->preamp += v, found = 1;
			continue;
		}
		if (strncasecmp(line, "Filter", 6) || !strchr(line, ':') || !HEAfter(strchr(line, ':'), "ON")) continue;
		const char *rest = strchr(line, ':') + 1;
		HEFilter f = { .q = M_SQRT1_2 };
		if (HEAfter(rest, "PK") || HEAfter(rest, "PEQ")) f.type = HEPeak;
		else if (HEAfter(rest, "LSC") || HEAfter(rest, "LS") || HEAfter(rest, "LSQ")) f.type = HELowShelf;
		else if (HEAfter(rest, "HSC") || HEAfter(rest, "HS") || HEAfter(rest, "HSQ")) f.type = HEHighShelf;
		else continue;
		if (!HENumber(rest, "Fc", &f.fc) || !HENumber(rest, "Gain", &f.gain) || f.fc <= 0) continue;
		if (HENumber(rest, "Q", &v) && v > 0) f.q = v;
		found = 1;
		if (out->n < HE_MAXF) out->f[out->n++] = f;
	}
	return found ? out->n : -1;
}

// RBJ Audio EQ Cookbook, shelves with the Q form of alpha; c = b0 b1 b2 a1 a2 over a0
static void HECoef(const HEFilter *f, double rate, double *c) {
	double A = pow(10, f->gain / 40), w = 2 * M_PI * f->fc / rate, cw = cos(w), alpha = sin(w) / (2 * f->q), s = 2 * sqrt(A) * alpha;
	double b0, b1, b2, a0, a1, a2;
	if (f->type == HEPeak) {
		b0 = 1 + alpha * A, b1 = -2 * cw, b2 = 1 - alpha * A;
		a0 = 1 + alpha / A, a1 = -2 * cw, a2 = 1 - alpha / A;
	} else if (f->type == HELowShelf) {
		b0 = A * ((A + 1) - (A - 1) * cw + s), b1 = 2 * A * ((A - 1) - (A + 1) * cw), b2 = A * ((A + 1) - (A - 1) * cw - s);
		a0 = (A + 1) + (A - 1) * cw + s, a1 = -2 * ((A - 1) + (A + 1) * cw), a2 = (A + 1) + (A - 1) * cw - s;
	} else {
		b0 = A * ((A + 1) + (A - 1) * cw + s), b1 = -2 * A * ((A - 1) + (A + 1) * cw), b2 = A * ((A + 1) + (A - 1) * cw - s);
		a0 = (A + 1) - (A - 1) * cw + s, a1 = 2 * ((A - 1) - (A + 1) * cw), a2 = (A + 1) - (A - 1) * cw - s;
	}
	c[0] = b0 / a0, c[1] = b1 / a0, c[2] = b2 / a0, c[3] = a1 / a0, c[4] = a2 / a0;
}

void HEDSPSet(HEDSP *d, const HEProfile *p, double rate, unsigned ch) {
	memset(d, 0, sizeof *d);
	d->rate = rate;
	d->ch = ch < HE_MAXCH ? ch : HE_MAXCH;
	d->gain = pow(10, p->preamp / 20);
	for (int i = 0; i < p->n; i++)
		if (p->f[i].fc < rate * 0.49) HECoef(&p->f[i], rate, d->c[d->n++]);
}

void HEDSPRun(HEDSP *d, float **p, unsigned stride, size_t frames) {
	for (unsigned c = 0; c < d->ch; c++) {
		float *x = p[c];
		for (size_t i = 0; i < frames; i++, x += stride) {
			double v = *x * d->gain;
			for (int k = 0; k < d->n; k++) {
				const double *q = d->c[k];
				double *z = d->z[k][c], y = q[0] * v + z[0];
				z[0] = q[1] * v - q[3] * y + z[1];
				z[1] = q[2] * v - q[4] * y;
				v = y;
			}
			*x = (float)v;
		}
	}
}

double HEResponse(const HEDSP *d, double hz) {
	double w = 2 * M_PI * hz / d->rate, db = 20 * log10(d->gain);
	for (int k = 0; k < d->n; k++) {
		const double *q = d->c[k];
		double nr = q[0] + q[1] * cos(w) + q[2] * cos(2 * w), ni = -q[1] * sin(w) - q[2] * sin(2 * w);
		double dr = 1 + q[3] * cos(w) + q[4] * cos(2 * w), di = -q[3] * sin(w) - q[4] * sin(2 * w);
		db += 10 * log10((nr * nr + ni * ni) / (dr * dr + di * di));
	}
	return db;
}
