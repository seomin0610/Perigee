#include "src/RLHangul.c"
#include <assert.h>
#include <stdio.h>
#include <wchar.h>

static void check(const wchar_t *ko, const char *want, const char *pieces) {
	unsigned short syl[32];
	int n = (int)wcslen(ko), ends[32];
	for (int i = 0; i < n; i++) syl[i] = (unsigned short)ko[i];
	char out[32 * 8 + 1], got[512] = "";
	RLHangul(syl, n, out, ends);
	for (int i = 0, from = 0; i < n; from = ends[i++]) {
		if (i) strcat(got, "|");
		strncat(got, out + from, ends[i] - from);
	}
	if (strcmp(out, want) || (pieces && strcmp(got, pieces))) {
		printf("%ls: %s (%s), want %s (%s)\n", ko, out, got, want, pieces ? pieces : "-");
		assert(0);
	}
}

int main(void) {
	check(L"사랑해", "saranghae", "sa|rang|hae");
	check(L"먹어", "meogeo", "meo|geo");
	check(L"있어", "isseo", 0);
	check(L"읽어", "ilgeo", "il|geo");
	check(L"좋아", "joa", "jo|a");
	check(L"좋다", "jota", "jo|ta");
	check(L"많다", "manta", "man|ta");
	check(L"축하", "chuka", "chu|ka");
	check(L"감사합니다", "gamsahamnida", 0);
	check(L"국물", "gungmul", 0);
	check(L"신라", "silla", "sil|la");
	check(L"설날", "seollal", 0);
	check(L"심리", "simni", 0);
	check(L"종로", "jongno", 0);
	check(L"같이", "gachi", "ga|chi");
	check(L"굳이", "guji", 0);
	check(L"학교", "hakgyo", 0);
	puts("ok");
}
