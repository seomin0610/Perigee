// Revised Romanization of Korean as it's said, ported from AETHER core/lyrics/Hangul.kt (GPL-3.0)
#include "RLHangul.h"
#include <string.h>

static const char *kIni[] = { "g", "kk", "n", "d", "tt", "r", "m", "b", "pp", "s", "ss", "", "j", "jj", "ch", "k", "t", "p", "h" };
static const char *kVow[] = { "a", "ae", "ya", "yae", "eo", "e", "yeo", "ye", "o", "wa", "wae", "oe", "yo", "u", "wo", "we", "wi", "yu", "eu", "ui", "i" };
static const int kParts[28][2] = {
	{ -1, -1 }, { 0, -1 }, { 1, -1 }, { 0, 9 }, { 2, -1 }, { 2, 12 }, { 2, 18 },
	{ 3, -1 }, { 5, -1 }, { 5, 0 }, { 5, 6 }, { 5, 7 }, { 5, 9 }, { 5, 16 },
	{ 5, 17 }, { 5, 18 }, { 6, -1 }, { 7, -1 }, { 7, 9 }, { 9, -1 }, { 10, -1 },
	{ 11, -1 }, { 12, -1 }, { 14, -1 }, { 15, -1 }, { 16, -1 }, { 17, -1 }, { 18, -1 },
};

enum { K, N, T, L, M, P, NG, NONE };
static const char *kSound[] = { "k", "n", "t", "l", "m", "p", "ng", "" };

static int sound(int f) {
	switch (f) {
		case 1: case 2: case 3: case 24: case 9: return K;
		case 4: case 5: case 6: return N;
		case 7: case 19: case 20: case 22: case 23: case 25: case 27: return T;
		case 8: case 11: case 12: case 13: case 15: return L;
		case 16: case 10: return M;
		case 17: case 26: case 14: case 18: return P;
		case 21: return NG;
		default: return NONE;
	}
}

static int firstOf(int f) {
	if (f == 3) return 1;
	if (f == 5 || f == 6) return 4;
	if (f >= 9 && f <= 15) return 8;
	if (f == 18) return 17;
	return f;
}

void RLHangul(const unsigned short *syl, int n, char *out, int *ends) {
	const char *carried = 0;
	*out = 0;
	for (int i = 0; i < n; i++) {
		int code = syl[i] - 0xAC00, ini = code / 588, vow = code % 588 / 28, fin = code % 28;
		strcat(out, carried ? carried : kIni[ini]);
		strcat(out, kVow[vow]);
		carried = 0;
		const int *parts = kParts[fin];
		int s = sound(fin);
		if (i + 1 == n) {
			strcat(out, kSound[s]);
			ends[i] = (int)strlen(out);
			break;
		}
		int nx = (syl[i + 1] - 0xAC00) / 588, nv = (syl[i + 1] - 0xAC00) % 588 / 28;
		if (fin == 0) {
		} else if (nx == 11) {
			if (fin == 21) strcat(out, "ng");
			else {
				int stays = parts[1] != -1, moving = stays ? parts[1] : parts[0];
				if (stays) strcat(out, kSound[sound(firstOf(fin))]);
				carried = moving == 18 ? "" : moving == 3 && nv == 20 ? "j" : moving == 16 && nv == 20 ? "ch" : moving == 5 ? "r" : kIni[moving];
			}
		} else if ((parts[0] == 18 || parts[1] == 18) && (nx == 0 || nx == 3 || nx == 12)) {
			if (parts[0] != 18) strcat(out, kSound[sound(firstOf(fin))]);
			carried = nx == 0 ? "k" : nx == 3 ? "t" : "ch";
		} else if (nx == 18 && (s == K || s == T || s == P)) {
			carried = s == K ? "k" : s == T ? "t" : "p";
		} else if (nx == 2 && s == L) {
			strcat(out, "l");
			carried = "l";
		} else if (nx == 2 || nx == 6) {
			strcat(out, s == K ? "ng" : s == T ? "n" : s == P ? "m" : kSound[s]);
		} else if (nx == 5) {
			strcat(out, s == N || s == L ? "l" : s == K ? "ng" : s == T ? "n" : s == P ? "m" : kSound[s]);
			carried = s == N || s == L ? "l" : "n";
		} else strcat(out, kSound[s]);
		ends[i] = (int)strlen(out);
	}
}
