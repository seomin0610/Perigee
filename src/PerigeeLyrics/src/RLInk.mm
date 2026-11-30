// Continuous line lyrics ported from AETHER (ui/lyrics/line, itself from PODIUM), GPL-3.0.
#import <UIKit/UIKit.h>
#import <CoreText/CoreText.h>
extern "C" {
#import "RL.h"
}
#include <vector>
#include <mutex>
#include <memory>
#include <unordered_map>
#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>

using std::vector;

namespace {

enum : uint8_t { kLift = 0, kLetter = 1, kHair = 2, kFlourish = 3 };
float InkWeight(uint8_t k) { return k == kLift ? 0.25f : k == kHair ? 0.8f : 1.f; }

#pragma mark - Paths

void Cubic(vector<float> &out, float x0, float y0, float x1, float y1, float x2, float y2, float x3, float y3, float tol, int depth = 0) {
	float ux = 3 * x1 - 2 * x0 - x3, uy = 3 * y1 - 2 * y0 - y3, vx = 3 * x2 - 2 * x3 - x0, vy = 3 * y2 - 2 * y3 - y0;
	if (std::max(ux * ux, vx * vx) + std::max(uy * uy, vy * vy) <= 16 * tol * tol || depth >= 10) {
		out.push_back(x3), out.push_back(y3);
		return;
	}
	float x01 = (x0 + x1) / 2, y01 = (y0 + y1) / 2, x12 = (x1 + x2) / 2, y12 = (y1 + y2) / 2, x23 = (x2 + x3) / 2, y23 = (y2 + y3) / 2;
	float xa = (x01 + x12) / 2, ya = (y01 + y12) / 2, xb = (x12 + x23) / 2, yb = (y12 + y23) / 2, xm = (xa + xb) / 2, ym = (ya + yb) / 2;
	Cubic(out, x0, y0, x01, y01, xa, ya, xm, ym, tol, depth + 1);
	Cubic(out, xm, ym, xb, yb, x23, y23, x3, y3, tol, depth + 1);
}

struct GridStroke { vector<float> p; bool mark; float lcx, lcy; };

vector<GridStroke> ParsePath(const char *path, float tol = 0.3f) {
	vector<GridStroke> out;
	const char *s = path;
	while (*s) {
		const char *end = strchr(s, '|');
		if (!end) end = s + strlen(s);
		const char *c = s;
		auto skip = [&] { while (c < end && (*c == ' ' || *c == ',')) c++; };
		auto num = [&] { skip(); char *e; float v = strtof(c, &e); c = e; return v; };
		GridStroke g = { {}, false, 0, 0 };
		skip();
		if (*c == '*') g.mark = true, c++;
		float x = num(), y = num(), cx = x, cy = y;
		g.p = { x, y };
		for (;;) {
			skip();
			if (c >= end) break;
			char op = *c++;
			if (op == 'L') {
				cx = x, cy = y, x = num(), y = num();
				g.p.push_back(x), g.p.push_back(y);
			} else if (op == 'Q') {
				float qx = num(), qy = num(), nx = num(), ny = num();
				float c1x = x + 2.f / 3 * (qx - x), c1y = y + 2.f / 3 * (qy - y), c2x = nx + 2.f / 3 * (qx - nx), c2y = ny + 2.f / 3 * (qy - ny);
				Cubic(g.p, x, y, c1x, c1y, c2x, c2y, nx, ny, tol);
				cx = c2x, cy = c2y, x = nx, y = ny;
			} else if (op == 'C') {
				float c1x = num(), c1y = num(), c2x = num(), c2y = num(), nx = num(), ny = num();
				Cubic(g.p, x, y, c1x, c1y, c2x, c2y, nx, ny, tol);
				cx = c2x, cy = c2y, x = nx, y = ny;
			} else break;
		}
		g.lcx = cx, g.lcy = cy;
		out.push_back(std::move(g));
		s = *end ? end + 1 : end;
	}
	return out;
}

#pragma mark - The hand

struct GlyphSrc { char16_t c; int advance, arrival; const char *path; };
struct MarkSrc { char16_t c; bool above; const char *path; };

const GlyphSrc kGlyphs[] = {
	{ 'a', 40, 70, "28,44 C 22,51 6,51 3,31 C 0,13 9,0 17,1 C 24,2 28,18 30,50 C 29,32 28,14 31,5 C 33,0 37,2 40,10" },
	{ 'b', 34, 60, "3,16 C 10,42 22,88 15,98 C 10,105 2,96 3,72 C 4,48 4,22 5,3 C 9,-2 20,-1 25,10 C 30,22 28,42 20,46 C 15,48 12,44 16,42 C 20,41 27,44 34,45" },
	{ 'c', 32, 60, "25,40 C 27,47 22,51 15,50 C 6,49 1,36 2,22 C 3,8 10,0 18,1 C 24,2 28,6 32,12" },
	{ 'd', 42, 70, "28,44 C 22,51 6,51 3,31 C 0,13 9,0 17,1 C 24,2 30,30 32,100 C 31,60 29,20 32,5 C 34,0 39,2 42,10" },
	{ 'e', 30, 30, "4,18 C 14,22 26,30 25,42 C 24,51 12,52 7,42 C 2,32 2,12 10,4 C 16,-1 24,1 30,10" },
	{ 'f', 28, 65, "4,18 C 12,48 22,92 15,99 C 9,104 4,95 5,75 C 6,45 7,5 7,-36 C 7,-46 15,-46 15,-34 C 15,-18 12,-4 28,8" },
	{ 'g', 36, 70, "28,44 C 22,51 6,51 3,31 C 0,13 9,0 17,1 C 24,2 28,18 30,50 C 30,20 30,-18 28,-34 C 26,-48 12,-46 12,-36 C 12,-24 24,-8 36,8" },
	{ 'h', 36, 65, "4,16 C 12,44 22,88 15,98 C 10,105 3,96 4,74 C 5,50 5,25 5,2 C 6,25 10,46 21,47 C 30,48 30,36 30,22 C 30,10 30,2 36,8" },
	{ 'i', 16, 75, "5,48 C 4,30 4,12 6,4 C 8,-1 12,1 16,9 | *4,63 L 7,69" },
	{ 'j', 20, 75, "7,48 C 7,20 8,-10 7,-32 C 6,-46 -5,-44 -3,-32 C -1,-20 10,-6 20,8 | *6,63 L 9,69" },
	{ 'k', 34, 65, "4,16 C 12,44 22,88 15,98 C 10,105 3,96 4,74 C 5,50 5,25 5,2 C 6,24 14,46 24,46 C 31,46 31,35 22,31 C 18,29 13,28 11,28 C 18,24 22,2 28,2 C 30,2 32,4 34,8" },
	{ 'l', 18, 65, "4,16 C 12,44 20,90 14,99 C 9,105 3,96 4,74 C 5,50 4,14 7,4 C 9,-1 14,1 18,9" },
	{ 'm', 50, 75, "4,47 C 4,30 4,10 4,1 C 5,25 9,46 15,47 C 21,48 22,36 22,24 L 22,1 C 23,25 27,46 34,47 C 40,48 41,36 41,24 C 41,10 41,2 50,8" },
	{ 'n', 34, 75, "4,47 C 4,30 4,10 4,1 C 5,25 9,46 16,47 C 23,48 24,36 24,24 C 24,10 24,2 34,8" },
	{ 'o', 32, 60, "19,49 C 10,50 3,38 3,24 C 3,8 10,0 16,1 C 23,2 27,14 27,28 C 27,42 22,50 16,48 C 12,46 14,42 20,44 C 24,45 28,46 32,46" },
	{ 'p', 34, 70, "4,47 C 4,20 4,-10 4,-44 C 4,-10 5,20 8,34 C 12,46 26,50 28,32 C 30,14 20,0 12,2 C 9,3 8,5 9,6 C 16,4 26,4 34,8" },
	{ 'q', 40, 70, "28,44 C 22,51 6,51 3,31 C 0,13 9,0 17,1 C 24,2 28,18 30,50 L 30,-38 C 30,-46 37,-44 37,-34 C 37,-20 32,-4 40,8" },
	{ 'r', 28, 75, "4,47 C 4,30 4,10 4,1 C 5,24 10,46 20,47 C 23,47 25,46 27,43" },
	{ 's', 28, 60, "4,22 C 8,32 12,44 15,51 C 18,40 27,28 25,14 C 23,2 12,-1 5,4 C 3,6 4,8 7,7 C 14,4 22,2 28,8" },
	{ 't', 26, 80, "8,76 C 7,50 6,20 8,6 C 10,-1 15,1 19,8 | 0,49 C 8,51 18,51 26,49" },
	{ 'u', 34, 75, "4,47 C 3,30 3,10 10,3 C 16,-2 24,4 26,20 L 27,48 C 26,30 26,10 28,4 C 30,0 32,2 34,8" },
	{ 'v', 30, 70, "3,47 C 5,30 9,12 13,1 C 17,14 22,34 24,47 C 25,49 26,47 30,46" },
	{ 'w', 44, 70, "3,47 C 5,30 8,12 11,1 C 14,14 17,30 21,40 C 24,30 27,14 31,1 C 34,14 37,34 38,47 C 39,49 40,47 44,46" },
	{ 'x', 30, 50, "3,44 C 10,48 14,40 15,24 C 16,8 20,0 30,8 | *27,46 L 4,2" },
	{ 'y', 34, 75, "4,47 C 3,30 3,10 10,3 C 16,-2 24,4 26,20 L 27,48 C 27,20 27,-10 25,-34 C 24,-46 12,-46 12,-36 C 12,-24 24,-10 34,8" },
	{ 'z', 30, 60, "3,47 C 10,49 20,49 26,48 C 18,34 10,16 3,1 C 10,3 20,0 30,8" },
	{ 'A', 58, 60, "2,1 C 12,32 20,62 27,90 C 34,62 42,30 49,6 C 51,0 54,0 58,5 | *13,36 C 24,38 34,38 44,36" },
	{ 'B', 50, 85, "6,1 L 6,90 C 30,92 40,84 40,70 C 40,56 28,48 10,48 C 34,48 46,38 46,24 C 46,8 30,0 6,1 C 20,-2 36,-1 50,6" },
	{ 'C', 46, 80, "44,78 C 38,88 30,91 24,90 C 10,88 2,66 2,44 C 2,18 14,0 28,1 C 36,2 42,6 46,12" },
	{ 'D', 54, 85, "6,1 L 6,90 | 6,90 C 36,90 50,70 50,44 C 50,16 34,0 6,1 C 20,-2 40,0 54,6" },
	{ 'E', 44, 80, "38,86 C 30,92 10,92 10,76 C 10,62 22,52 30,50 C 14,50 2,40 2,24 C 2,6 18,-2 30,1 C 36,2 40,5 44,10" },
	{ 'F', 44, 10, "4,88 C 18,92 32,88 44,90 | 14,90 C 14,60 13,30 12,1 | 4,46 C 14,48 26,48 36,46" },
	{ 'G', 52, 80, "46,76 C 40,88 30,91 24,90 C 10,88 2,66 2,44 C 2,18 14,0 28,1 C 40,2 46,14 46,38 | 32,40 C 40,40 46,40 52,40" },
	{ 'H', 54, 85, "6,90 L 6,1 | 48,90 L 48,1 C 50,-1 52,1 54,6 | *6,46 L 48,46" },
	{ 'I', 22, 10, "3,88 C 8,90 14,90 19,89 | 11,89 C 11,60 11,30 11,1 | 3,1 C 9,0 15,0 21,2" },
	{ 'J', 40, 85, "30,90 L 30,10 C 30,-30 22,-44 14,-44 C 6,-44 4,-34 10,-24 C 18,-12 30,-2 40,8" },
	{ 'K', 48, 85, "6,90 L 6,1 | 44,90 C 30,72 18,56 7,44 C 20,34 32,12 40,2 C 42,0 45,1 48,6" },
	{ 'L', 44, 85, "8,90 C 8,60 8,30 8,1 C 20,1 32,1 44,2" },
	{ 'M', 64, 80, "4,1 C 6,30 8,60 10,90 C 18,62 26,36 32,14 C 38,36 46,62 54,90 C 56,60 58,30 60,1 C 61,0 63,1 64,4" },
	{ 'N', 54, 80, "5,1 C 5,30 5,60 6,90 C 18,60 32,30 46,1 C 46,30 47,60 48,90" },
	{ 'O', 56, 80, "30,90 C 14,90 3,70 3,44 C 3,18 14,0 28,1 C 42,2 53,20 53,46 C 53,72 42,90 30,90 C 24,90 22,84 28,82 C 36,80 46,80 56,82" },
	{ 'P', 48, 85, "6,88 C 30,92 44,84 44,68 C 44,52 30,46 6,46 | 6,90 C 6,60 6,30 6,4 C 7,-1 10,0 13,4" },
	{ 'Q', 58, 80, "30,90 C 14,90 3,70 3,44 C 3,18 14,0 28,1 C 42,2 53,20 53,46 C 53,72 42,90 30,90 | 32,18 C 40,8 48,0 58,2" },
	{ 'R', 48, 85, "6,1 L 6,90 C 30,92 42,84 42,68 C 42,52 30,46 8,46 C 22,40 34,10 42,2 C 44,0 46,1 48,6" },
	{ 'S', 44, 80, "40,80 C 36,88 28,91 22,90 C 10,89 4,80 4,70 C 4,48 40,48 40,24 C 40,6 28,-1 18,0 C 10,1 4,6 2,12" },
	{ 'T', 50, 10, "2,88 C 18,91 34,89 50,90 | 26,90 C 26,60 25,30 24,1 C 26,-1 30,0 34,6" },
	{ 'U', 52, 80, "4,90 C 4,60 4,30 10,10 C 16,-2 36,-2 42,10 C 46,20 46,60 46,90 C 46,60 46,30 47,4 C 48,0 50,1 52,6" },
	{ 'V', 50, 80, "2,90 C 10,60 18,30 25,1 C 32,30 40,60 48,90" },
	{ 'W', 70, 80, "2,90 C 8,60 14,30 18,1 C 24,30 30,56 35,70 C 40,56 46,30 52,1 C 56,30 62,60 68,90" },
	{ 'X', 52, 60, "2,90 C 16,60 32,30 44,4 C 46,0 49,0 52,5 | *46,90 L 2,1" },
	{ 'Y', 48, 80, "2,90 C 8,72 16,56 24,46 C 32,56 40,72 46,90 | 24,46 L 24,1 C 26,-1 30,0 34,6" },
	{ 'Z', 46, 10, "4,88 C 16,90 30,90 42,89 C 30,60 16,30 3,1 C 16,3 30,0 46,6" },
	{ '0', 40, 80, "20,80 C 8,80 2,60 2,40 C 2,18 8,0 20,0 C 32,0 38,18 38,40 C 38,62 32,80 20,80" },
	{ '1', 28, 60, "6,64 C 12,68 18,74 20,80 C 20,54 20,28 20,1" },
	{ '2', 40, 80, "4,64 C 6,76 14,80 20,80 C 30,80 36,72 36,62 C 36,44 12,24 3,1 C 16,2 28,1 40,2" },
	{ '3', 38, 60, "4,72 C 8,78 14,80 20,80 C 30,80 34,72 34,64 C 34,52 24,46 14,45 C 26,45 36,38 36,24 C 36,8 26,-1 18,0 C 10,0 4,4 2,10" },
	{ '4', 42, 80, "30,1 L 30,80 C 20,62 10,46 2,28 C 14,28 30,28 42,28" },
	{ '5', 38, 10, "34,80 C 24,80 14,80 8,80 C 7,66 6,54 6,46 C 12,52 18,52 22,52 C 32,52 36,40 36,26 C 36,10 26,0 18,0 C 10,0 4,4 2,10" },
	{ '6', 40, 80, "32,78 C 26,80 22,80 20,80 C 8,80 2,60 2,34 C 2,12 10,0 20,0 C 30,0 36,10 36,22 C 36,36 28,46 20,46 C 12,46 6,40 4,30" },
	{ '7', 38, 10, "2,80 C 14,80 26,80 38,80 C 28,56 20,30 14,1" },
	{ '8', 40, 80, "20,46 C 10,50 6,58 6,66 C 6,76 12,80 20,80 C 28,80 34,76 34,66 C 34,58 30,50 20,46 C 8,42 2,34 2,22 C 2,8 10,0 20,0 C 30,0 38,8 38,22 C 38,34 32,42 20,46" },
	{ '9', 40, 80, "36,56 C 34,70 28,80 20,80 C 10,80 4,70 4,58 C 4,46 12,38 20,38 C 30,38 36,48 36,58 C 36,40 34,20 30,1" },
	{ '.', 12, 0, "6,1 C 8,1 8,4 6,4 C 4,4 4,1 6,1" },
	{ ',', 12, 80, "7,4 C 7,0 6,-6 3,-10" },
	{ '\'', 10, 80, "6,84 C 6,78 5,72 3,66" },
	{ u'’', 10, 80, "6,84 C 6,78 5,72 3,66" },
	{ u'‘', 10, 80, "5,66 C 3,72 4,78 6,84" },
	{ '"', 18, 80, "6,84 C 6,78 5,72 4,66 | 14,84 C 14,78 13,72 12,66" },
	{ u'“', 18, 80, "4,66 C 3,72 4,78 6,84 | 12,66 C 11,72 12,78 14,84" },
	{ u'”', 18, 80, "6,84 C 6,78 5,72 4,66 | 14,84 C 14,78 13,72 12,66" },
	{ '!', 14, 80, "7,90 C 7,60 7,40 7,22 | 7,1 C 9,1 9,4 7,4 C 5,4 5,1 7,1" },
	{ u'¡', 14, 80, "7,46 C 9,46 9,49 7,49 C 5,49 5,46 7,46 | 7,26 C 7,10 7,-10 7,-40" },
	{ '?', 36, 80, "4,72 C 6,84 14,90 20,90 C 30,90 34,82 34,72 C 34,56 18,50 18,24 | 18,1 C 20,1 20,4 18,4 C 16,4 16,1 18,1" },
	{ u'¿', 36, 80, "18,46 C 20,46 20,49 18,49 C 16,49 16,46 18,46 | 18,26 C 18,0 2,-6 2,-20 C 2,-30 6,-38 16,-38 C 22,-38 30,-34 32,-22" },
	{ '-', 24, 0, "3,30 C 10,31 16,31 22,30" },
	{ u'–', 32, 0, "3,30 C 12,31 22,31 30,30" },
	{ u'—', 44, 0, "3,30 C 16,31 30,31 42,30" },
	{ ':', 12, 80, "6,40 C 8,40 8,43 6,43 C 4,43 4,40 6,40 | 6,1 C 8,1 8,4 6,4 C 4,4 4,1 6,1" },
	{ ';', 12, 80, "6,40 C 8,40 8,43 6,43 C 4,43 4,40 6,40 | 7,4 C 7,0 6,-6 3,-10" },
	{ '(', 20, 100, "16,92 C 6,74 2,50 2,30 C 2,10 6,-12 16,-30" },
	{ ')', 20, 80, "4,92 C 14,74 18,50 18,30 C 18,10 14,-12 4,-30" },
	{ '[', 20, 180, "16,92 L 6,92 L 6,-30 L 16,-30" },
	{ ']', 20, 0, "4,92 L 14,92 L 14,-30 L 4,-30" },
	{ '&', 48, 60, "44,2 C 30,20 14,44 10,60 C 6,76 12,86 20,86 C 28,86 32,78 30,70 C 28,60 18,52 10,44 C 2,36 2,22 6,12 C 12,0 30,0 44,30" },
	{ '/', 30, 75, "2,-10 L 28,92" },
	{ '+', 34, 90, "17,52 L 17,14 | 3,33 L 31,33" },
	{ u'…', 36, 0, "6,1 C 8,1 8,4 6,4 C 4,4 4,1 6,1 | 18,1 C 20,1 20,4 18,4 C 16,4 16,1 18,1 | 30,1 C 32,1 32,4 30,4 C 28,4 28,1 30,1" },
};

const MarkSrc kMarks[] = {
	{ 0x0301, true, "-2,6 L 6,16" },
	{ 0x0300, true, "-6,16 L 2,6" },
	{ 0x0302, true, "-7,6 L 0,15 L 7,6" },
	{ 0x030C, true, "-7,15 L 0,6 L 7,15" },
	{ 0x0308, true, "-6,9 L -5,13 | 5,9 L 6,13" },
	{ 0x0303, true, "-8,8 C -4,15 0,8 3,11 C 5,13 7,13 8,14" },
	{ 0x030A, true, "0,6 C 4,6 4,14 0,14 C -4,14 -4,6 0,6" },
	{ 0x0304, true, "-7,10 L 7,10" },
	{ 0x0306, true, "-6,14 C -4,6 4,6 6,14" },
	{ 0x0307, true, "0,8 L 1,12" },
	{ 0x030B, true, "-6,6 L -1,16 | 2,6 L 7,16" },
	{ 0x0327, false, "0,0 C 5,-3 6,-9 -1,-12" },
	{ 0x0328, false, "2,0 C -4,-4 -4,-12 4,-12" },
};

const float kUnit = 100, kSlant = 0.16f, kWidth = 1.08f, kAscent = 1, kDescent = 0.45f, kLetterGap = 0.05f, kSpace = 0.26f;

struct Stroke { vector<float> p; bool mark; };

struct Glyph {
	float advance;
	vector<Stroke> strokes;
	int exitStroke;
	float ax, ay, ex, ey;
	bool joins;
	float entryX() const { return strokes[0].p[0]; }
	float entryY() const { return strokes[0].p[1]; }
	float exitPX() const { return strokes[exitStroke].p[strokes[exitStroke].p.size() - 2]; }
	float exitPY() const { return strokes[exitStroke].p.back(); }
};

Glyph *Traced(vector<vector<float>> contours, float advance) {
	vector<Stroke> strokes;
	for (auto &c : contours)
		if (c.size() >= 4) strokes.push_back({ std::move(c), false });
	if (strokes.empty()) return nullptr;
	int last = (int)strokes.size() - 1;
	return new Glyph{ advance, std::move(strokes), last, 1, 0, 1, 0, false };
}

const GlyphSrc *SourceFor(uint32_t c) {
	for (auto &g : kGlyphs)
		if (g.c == c) return &g;
	return nullptr;
}

const MarkSrc *MarkFor(uint32_t c) {
	for (auto &m : kMarks)
		if (m.c == c) return &m;
	return nullptr;
}

void Direction(float x, float y, float &ox, float &oy) {
	float tx = x * kWidth + y * kSlant, ty = -y, l = hypotf(tx, ty);
	if (l <= 0) ox = 1, oy = 0;
	else ox = tx / l, oy = ty / l;
}

Glyph *Compose(const GlyphSrc &src, const vector<const MarkSrc *> &accents) {
	bool upper = src.c >= 'A' && src.c <= 'Z', lower = src.c >= 'a' && src.c <= 'z';
	bool above = std::any_of(accents.begin(), accents.end(), [](const MarkSrc *m) { return m->above; });
	bool dotless = above && (src.c == 'i' || src.c == 'j');
	vector<GridStroke> all;
	for (auto &s : ParsePath(src.path))
		if (!(dotless && s.mark)) all.push_back(s);
	if (!accents.empty()) {
		float minX = INFINITY, maxX = -INFINITY, top = upper ? 90 : 50;
		for (auto &s : all) {
			if (s.mark) continue;
			for (size_t i = 0; i < s.p.size(); i += 2) {
				minX = std::min(minX, s.p[i]), maxX = std::max(maxX, s.p[i]);
				if (s.p[i + 1] > top && !lower) top = s.p[i + 1];
			}
		}
		float centre = (minX + maxX) / 2, up = top + 4;
		for (auto *a : accents) {
			float dy = a->above ? up : 0;
			for (auto &s : ParsePath(a->path)) {
				for (size_t i = 0; i < s.p.size(); i += 2) s.p[i] += centre, s.p[i + 1] += dy;
				all.push_back({ s.p, true, s.lcx + centre, s.lcy + dy });
			}
			if (a->above) up += 12;
		}
	}
	int exit = 0;
	for (int i = 0; i < (int)all.size(); i++)
		if (!all[i].mark) exit = i;
	auto &es = all[exit];
	float ex = es.p[es.p.size() - 2] - es.lcx, ey = es.p.back() - es.lcy, rad = src.arrival * (float)M_PI / 180;
	Glyph *g = new Glyph();
	g->advance = src.advance * kWidth / kUnit;
	for (auto &s : all) {
		Stroke st = { vector<float>(s.p.size()), s.mark };
		for (size_t i = 0; i < s.p.size(); i += 2) st.p[i] = (s.p[i] * kWidth + s.p[i + 1] * kSlant) / kUnit, st.p[i + 1] = -s.p[i + 1] / kUnit;
		g->strokes.push_back(std::move(st));
	}
	g->exitStroke = exit;
	Direction(cosf(rad), sinf(rad), g->ax, g->ay);
	if (ex == 0 && ey == 0) g->ex = 1, g->ey = 0;
	else Direction(ex, ey, g->ex, g->ey);
	g->joins = upper || lower;
	return g;
}

std::mutex gHandLock;
std::unordered_map<uint32_t, Glyph *> gHand;

Glyph *HandGlyph(uint32_t cp) {
	std::lock_guard<std::mutex> lock(gHandLock);
	auto it = gHand.find(cp);
	if (it != gHand.end()) return it->second;
	Glyph *g = nullptr;
	if (const GlyphSrc *src = SourceFor(cp)) g = Compose(*src, {});
	else {
		NSString *d = [[NSString alloc] initWithBytes:&cp length:4 encoding:NSUTF32LittleEndianStringEncoding].decomposedStringWithCanonicalMapping;
		const GlyphSrc *base = d.length >= 2 ? SourceFor([d characterAtIndex:0]) : nullptr;
		vector<const MarkSrc *> accents;
		for (NSUInteger i = 1; base && i < d.length; i++) {
			const MarkSrc *m = MarkFor([d characterAtIndex:i]);
			if (!m) base = nullptr;
			else accents.push_back(m);
		}
		if (base) g = Compose(*base, accents);
	}
	gHand[cp] = g;
	return g;
}

#pragma mark - Outlines

struct Flatten { vector<vector<float>> contours; vector<float> cur; float px, py, sx, sy, slant; };

void FlatAdd(Flatten *f, float x, float y) {
	float yd = -y;
	f->cur.push_back((x - yd * f->slant) / 100), f->cur.push_back(yd / 100);
	f->px = x, f->py = y;
}

void FlatEnd(Flatten *f) {
	if (f->cur.size() >= 4) f->contours.push_back(f->cur);
	f->cur.clear();
}

vector<vector<float>> Contours(CGPathRef path, float slant) {
	Flatten state = {};
	state.slant = slant;
	Flatten *f = &state;
	CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
		CGPoint *p = e->points;
		vector<float> pts;
		switch (e->type) {
		case kCGPathElementMoveToPoint:
			FlatEnd(f);
			f->sx = p[0].x, f->sy = p[0].y;
			FlatAdd(f, p[0].x, p[0].y);
			break;
		case kCGPathElementAddLineToPoint: FlatAdd(f, p[0].x, p[0].y); break;
		case kCGPathElementAddQuadCurveToPoint: {
			float c1x = f->px + 2.f / 3 * (p[0].x - f->px), c1y = f->py + 2.f / 3 * (p[0].y - f->py);
			float c2x = p[1].x + 2.f / 3 * (p[0].x - p[1].x), c2y = p[1].y + 2.f / 3 * (p[0].y - p[1].y);
			Cubic(pts, f->px, f->py, c1x, c1y, c2x, c2y, p[1].x, p[1].y, 0.6f);
			for (size_t i = 0; i < pts.size(); i += 2) FlatAdd(f, pts[i], pts[i + 1]);
			break;
		}
		case kCGPathElementAddCurveToPoint:
			Cubic(pts, f->px, f->py, p[0].x, p[0].y, p[1].x, p[1].y, p[2].x, p[2].y, 0.6f);
			for (size_t i = 0; i < pts.size(); i += 2) FlatAdd(f, pts[i], pts[i + 1]);
			break;
		case kCGPathElementCloseSubpath:
			if (f->px != f->sx || f->py != f->sy) FlatAdd(f, f->sx, f->sy);
			FlatEnd(f);
			break;
		}
	});
	FlatEnd(f);
	return state.contours;
}

CGPathRef OutlinePath(NSString *text, float *advance) {
	static CTFontRef font;
	static dispatch_once_t once;
	dispatch_once(&once, ^{ font = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 92, NULL); });
	NSAttributedString *as = [[NSAttributedString alloc] initWithString:text attributes:@{ (id)kCTFontAttributeName: (__bridge id)font }];
	CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)as);
	*advance = CTLineGetTypographicBounds(line, NULL, NULL, NULL) / 100;
	CGMutablePathRef path = CGPathCreateMutable();
	for (id r in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
		CTRunRef run = (__bridge CTRunRef)r;
		CTFontRef rf = (CTFontRef)CFDictionaryGetValue(CTRunGetAttributes(run), kCTFontAttributeName);
		CFIndex n = CTRunGetGlyphCount(run);
		vector<CGGlyph> glyphs(n);
		vector<CGPoint> pos(n);
		CTRunGetGlyphs(run, CFRangeMake(0, n), glyphs.data());
		CTRunGetPositions(run, CFRangeMake(0, n), pos.data());
		for (CFIndex i = 0; i < n; i++) {
			CGAffineTransform t = CGAffineTransformMakeTranslation(pos[i].x, pos[i].y);
			CGPathRef g = CTFontCreatePathForGlyph(rf, glyphs[i], &t);
			if (g) CGPathAddPath(path, NULL, g), CGPathRelease(g);
		}
	}
	CFRelease(line);
	return path;
}

bool IsRTL(NSString *text) {
	for (NSUInteger i = 0; i < text.length; i++) {
		unichar c = [text characterAtIndex:i];
		if ((c >= 0x0590 && c <= 0x08FF) || (c >= 0xFB1D && c <= 0xFDFF) || (c >= 0xFE70 && c <= 0xFEFF)) return true;
		if ([NSCharacterSet.letterCharacterSet characterIsMember:c]) return false;
	}
	return false;
}

std::mutex gOutlineLock;
std::unordered_map<uint32_t, Glyph *> gOutline;
NSMutableDictionary<NSString *, NSValue *> *gWords;

Glyph *OutlineGlyph(uint32_t cp) {
	std::lock_guard<std::mutex> lock(gOutlineLock);
	auto it = gOutline.find(cp);
	if (it != gOutline.end()) return it->second;
	Glyph *g = nullptr;
	NSString *s = [[NSString alloc] initWithBytes:&cp length:4 encoding:NSUTF32LittleEndianStringEncoding];
	if (s.length && ![NSCharacterSet.whitespaceAndNewlineCharacterSet longCharacterIsMember:cp] && ![NSCharacterSet.controlCharacterSet longCharacterIsMember:cp]) {
		float adv;
		CGPathRef p = OutlinePath(s, &adv);
		g = Traced(Contours(p, kSlant), std::max(0.2f, adv));
		CGPathRelease(p);
	}
	gOutline[cp] = g;
	return g;
}

template <typename F> void EachCodePoint(NSString *s, F f) {
	for (NSUInteger i = 0; i < s.length; i++) {
		unichar c = [s characterAtIndex:i];
		uint32_t cp = c;
		if (CFStringIsSurrogateHighCharacter(c) && i + 1 < s.length) cp = CFStringGetLongCharacterForSurrogatePair(c, [s characterAtIndex:++i]);
		f(cp);
	}
}

Glyph *OutlineWord(NSString *word) {
	bool hand = true;
	EachCodePoint(word, [&](uint32_t cp) {
		if (hand && [NSCharacterSet.letterCharacterSet longCharacterIsMember:cp] && !HandGlyph(cp)) hand = false;
	});
	if (hand) return nullptr;
	std::lock_guard<std::mutex> lock(gOutlineLock);
	if (!gWords) gWords = [NSMutableDictionary dictionary];
	if (NSValue *v = gWords[word]) return (Glyph *)v.pointerValue;
	float adv;
	CGPathRef p = OutlinePath(word, &adv);
	if (@available(iOS 16.0, *)) {
		CGPathRef whole = CGPathCreateCopyByNormalizing(p, false);
		if (whole) CGPathRelease(p), p = whole;
	}
	auto contours = Contours(p, 0);
	CGPathRelease(p);
	bool rtl = IsRTL(word);
	auto edge = [rtl](const vector<float> &c) {
		float at = c[0];
		for (size_t i = 0; i < c.size(); i += 2) at = rtl ? std::max(at, c[i]) : std::min(at, c[i]);
		return at;
	};
	std::stable_sort(contours.begin(), contours.end(), [&](const vector<float> &a, const vector<float> &b) { return rtl ? edge(a) > edge(b) : edge(a) < edge(b); });
	Glyph *g = Traced(std::move(contours), std::max(0.2f, adv));
	gWords[word] = [NSValue valueWithPointer:g];
	return g;
}

#pragma mark - Phrase setting

struct Placed {
	const Glyph *g;
	float x, baseline, scale;
	float entryX() const { return x + g->entryX() * scale; }
	float entryY() const { return baseline + g->entryY() * scale; }
	float exitX() const { return x + g->exitPX() * scale; }
	float exitY() const { return baseline + g->exitPY() * scale; }
};
struct PWord { vector<Placed> glyphs; int row; };
struct Layout {
	vector<PWord> words;
	float scale, left, top, right, bottom;
	const Placed *first() const {
		for (auto &w : words)
			if (!w.glyphs.empty()) return &w.glyphs.front();
		return nullptr;
	}
	const Placed *last() const {
		for (auto it = words.rbegin(); it != words.rend(); ++it)
			if (!it->glyphs.empty()) return &it->glyphs.back();
		return nullptr;
	}
};

const float kRowPitch = 1.42f, kRowIndent = 0.22f, kMinScale = 0.42f;

NSArray<NSString *> *SplitWords(NSString *text) {
	NSMutableArray *out = [NSMutableArray array];
	for (NSString *w in [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet])
		if (w.length) [out addObject:w];
	return out;
}

float WordWidth(const vector<const Glyph *> &w, float scale) {
	float sum = 0;
	for (auto *g : w) sum += g->advance;
	return (sum + kLetterGap * std::max(0, (int)w.size() - 1)) * scale;
}

float RowWidth(const vector<vector<const Glyph *>> &words, const vector<int> &row, float scale) {
	float sum = 0;
	for (int i : row) sum += WordWidth(words[i], scale);
	return sum + kSpace * scale * std::max(0, (int)row.size() - 1);
}

vector<vector<int>> Wrap(const vector<vector<const Glyph *>> &words, float maxW, float scale) {
	vector<vector<int>> rows;
	vector<int> cur;
	float used = 0;
	for (int i = 0; i < (int)words.size(); i++) {
		float w = WordWidth(words[i], scale), limit = maxW - rows.size() * kRowIndent * scale, need = cur.empty() ? w : used + kSpace * scale + w;
		if (cur.empty() || need <= limit) cur.push_back(i), used = need;
		else rows.push_back(cur), cur = { i }, used = w;
	}
	if (!cur.empty()) rows.push_back(cur);
	return rows;
}

float BlockHeight(size_t rows, float scale) { return rows ? (kAscent + (rows - 1) * kRowPitch + kDescent) * scale : 0; }

Layout SetPhrase(NSString *text, float left, float top, float maxW, float maxH) {
	bool rtl = IsRTL(text);
	vector<vector<const Glyph *>> words;
	for (NSString *word in SplitWords(text)) {
		vector<const Glyph *> gs;
		if (Glyph *whole = OutlineWord(word)) gs.push_back(whole);
		else EachCodePoint(word, [&](uint32_t cp) {
			Glyph *g = HandGlyph(cp) ?: OutlineGlyph(cp);
			if (g) gs.push_back(g);
		});
		words.push_back(gs);
	}
	float scale = 1;
	vector<vector<int>> rows;
	for (;;) {
		rows = Wrap(words, maxW, scale);
		float widest = 0;
		for (auto &r : rows) widest = std::max(widest, RowWidth(words, r, scale));
		if ((BlockHeight(rows.size(), scale) <= maxH && widest <= maxW) || scale <= kMinScale) break;
		scale = std::max(kMinScale, scale * 0.9f);
	}
	Layout out = { {}, scale, left, top, left, top + BlockHeight(rows.size(), scale) };
	for (int r = 0; r < (int)rows.size(); r++) {
		float start = left + r * kRowIndent * scale, width = RowWidth(words, rows[r], scale), baseline = top + kAscent * scale + r * kRowPitch * scale;
		float cursor = rtl ? start + width : start;
		for (size_t k = 0; k < rows[r].size(); k++) {
			auto &w = words[rows[r][k]];
			if (k > 0) cursor += kSpace * scale * (rtl ? -1 : 1);
			float wordStart = rtl ? cursor - WordWidth(w, scale) : cursor, x = wordStart;
			PWord pw = { {}, r };
			for (size_t g = 0; g < w.size(); g++) {
				if (g > 0) x += kLetterGap * scale;
				pw.glyphs.push_back({ w[g], x, baseline, scale });
				x += w[g]->advance * scale;
			}
			cursor = rtl ? wordStart : x;
			out.words.push_back(std::move(pw));
		}
		out.right = std::max(out.right, start + width);
	}
	return out;
}

#pragma mark - Ink paths

struct PenPoint { float x, y, dx, dy; };

struct InkPath {
	vector<float> xs, ys, tau;
	vector<uint8_t> kinds;
	float minX = 0, minY = 0, maxX = 0, maxY = 0;
	int count() const { return (int)xs.size(); }
	float length() const { return tau.empty() ? 0 : tau.back(); }
	int segmentAt(float t) const {
		int n = count();
		if (n < 2 || t <= 0) return 0;
		if (t >= length()) return n - 2;
		int lo = 0, hi = n - 1;
		while (hi - lo > 1) {
			int mid = (lo + hi) / 2;
			if (tau[mid] <= t) lo = mid;
			else hi = mid;
		}
		return lo;
	}
	float fractionIn(int s, float t) const {
		if (count() < 2) return 0;
		float a = tau[s], b = tau[s + 1];
		return b <= a ? 1 : std::clamp((t - a) / (b - a), 0.f, 1.f);
	}
	float xAt(float t) const {
		if (count() < 2) return xs.empty() ? 0 : xs[0];
		int s = segmentAt(t);
		return xs[s] + (xs[s + 1] - xs[s]) * fractionIn(s, t);
	}
	float yAt(float t) const {
		if (count() < 2) return ys.empty() ? 0 : ys[0];
		int s = segmentAt(t);
		return ys[s] + (ys[s + 1] - ys[s]) * fractionIn(s, t);
	}
	bool inkAt(float t) const { return count() >= 2 && kinds[segmentAt(t)] != kLift; }
};

struct Builder {
	InkPath p;
	float x() const { return p.xs.back(); }
	float y() const { return p.ys.back(); }
	float time() const { return p.tau.empty() ? 0 : p.tau.back(); }
	void add(float x, float y, uint8_t kind) {
		if (!p.xs.empty()) {
			p.kinds.push_back(kind);
			p.tau.push_back(p.tau.back() + hypotf(x - p.xs.back(), y - p.ys.back()) * InkWeight(kind));
		} else p.tau.push_back(0);
		p.xs.push_back(x), p.ys.push_back(y);
	}
	void moveTo(float x, float y) {
		if (p.xs.empty()) add(x, y, kLift);
		else lineTo(x, y, kLift);
	}
	void lineTo(float x, float y, uint8_t kind) {
		if (!p.xs.empty() && x == p.xs.back() && y == p.ys.back()) return;
		add(x, y, kind);
	}
	void stroke(const vector<float> &pts, float dx, float dy, float scale, uint8_t kind) {
		moveTo(dx + pts[0] * scale, dy + pts[1] * scale);
		for (size_t i = 2; i < pts.size(); i += 2) lineTo(dx + pts[i] * scale, dy + pts[i + 1] * scale, kind);
	}
	void cubicTo(float c1x, float c1y, float c2x, float c2y, float x2, float y2, uint8_t kind) {
		vector<float> s;
		Cubic(s, x(), y(), c1x, c1y, c2x, c2y, x2, y2, 0.004f);
		for (size_t i = 0; i < s.size(); i += 2) lineTo(s[i], s[i + 1], kind);
	}
	void connect(PenPoint from, float tx, float ty, float ax, float ay, uint8_t kind) {
		float d = hypotf(tx - from.x, ty - from.y);
		if (d < 1e-4f) return;
		float k = std::clamp(d * 0.45f, 0.02f, 0.6f);
		cubicTo(from.x + from.dx * k, from.y + from.dy * k, tx - ax * k, ty - ay * k, tx, ty, kind);
	}
	void through(const float *xs, const float *ys, int n, float sx, float sy, float ex, float ey, uint8_t kind) {
		vector<float> tx(n), ty(n);
		tx[0] = sx, ty[0] = sy, tx[n - 1] = ex, ty[n - 1] = ey;
		for (int i = 1; i < n - 1; i++) {
			float dx = xs[i + 1] - xs[i - 1], dy = ys[i + 1] - ys[i - 1], l = hypotf(dx, dy);
			if (l <= 0) l = 1;
			tx[i] = dx / l, ty[i] = dy / l;
		}
		for (int i = 0; i < n - 1; i++) {
			float k = hypotf(xs[i + 1] - xs[i], ys[i + 1] - ys[i]) * 0.38f;
			cubicTo(xs[i] + tx[i] * k, ys[i] + ty[i] * k, xs[i + 1] - tx[i + 1] * k, ys[i + 1] - ty[i + 1] * k, xs[i + 1], ys[i + 1], kind);
		}
	}
	void route(PenPoint from, PenPoint to, float gapY) {
		if (to.x > from.x + 0.4f) {
			float k = std::clamp(hypotf(to.x - from.x, to.y - from.y) * 0.45f, 0.1f, 1.8f);
			cubicTo(from.x + from.dx * k, from.y + from.dy * k, to.x - to.dx * k, to.y - to.dy * k, to.x, to.y, kFlourish);
			return;
		}
		float gap = std::max(gapY, from.y + 0.25f);
		float xs[] = { from.x, from.x + 0.42f, from.x - 0.05f, to.x - 0.45f, to.x };
		float ys[] = { from.y, (from.y + gap) / 2 + 0.05f, gap, gap + 0.04f, to.y };
		float dx = to.x - xs[3], dy = to.y - ys[3], l = hypotf(dx, dy);
		if (l <= 0) l = 1;
		float ax = to.dx + dx / l, ay = to.dy + dy / l, al = hypotf(ax, ay);
		if (al <= 0) al = 1;
		through(xs, ys, 5, from.dx, from.dy, ax / al, ay / al, kFlourish);
	}
	InkPath build() {
		if (p.xs.empty()) return p;
		p.minX = *std::min_element(p.xs.begin(), p.xs.end()), p.maxX = *std::max_element(p.xs.begin(), p.xs.end());
		p.minY = *std::min_element(p.ys.begin(), p.ys.end()), p.maxY = *std::max_element(p.ys.begin(), p.ys.end());
		return p;
	}
};

#pragma mark - Motifs

struct Motif {
	vector<float> p, beads, glints;
	float length = 0;
	float width() const { return p[p.size() - 2]; }
	float exitY() const { return p.back(); }
};

bool Intersect(const vector<float> &p, int a, int b, float &t) {
	float x1 = p[a * 2], y1 = p[a * 2 + 1], x2 = p[a * 2 + 2], y2 = p[a * 2 + 3], x3 = p[b * 2], y3 = p[b * 2 + 1], x4 = p[b * 2 + 2], y4 = p[b * 2 + 3];
	float d = (x2 - x1) * (y4 - y3) - (y2 - y1) * (x4 - x3);
	if (d == 0) return false;
	float ta = ((x3 - x1) * (y4 - y3) - (y3 - y1) * (x4 - x3)) / d, tb = ((x3 - x1) * (y2 - y1) - (y3 - y1) * (x2 - x1)) / d;
	t = tb;
	return ta > 0.001f && ta < 0.999f && tb > 0.001f && tb < 0.999f;
}

Motif MakeMotif(const char *path, vector<float> beads = {}) {
	Motif m;
	auto grid = ParsePath(path)[0].p;
	m.p.resize(grid.size());
	for (size_t i = 0; i < grid.size(); i += 2) m.p[i] = grid[i] / 100, m.p[i + 1] = -grid[i + 1] / 100;
	int n = (int)m.p.size() / 2;
	vector<float> lens(n);
	for (int i = 1; i < n; i++) lens[i] = lens[i - 1] + hypotf(m.p[i * 2] - m.p[i * 2 - 2], m.p[i * 2 + 1] - m.p[i * 2 - 1]);
	m.length = lens[n - 1];
	m.beads = beads;
	for (int j = 1; j < n && m.length > 0; j++)
		for (int i = 1; i < j - 1; i++) {
			float t;
			if (!Intersect(m.p, i - 1, j - 1, t)) continue;
			float at = (lens[j - 1] + (lens[j] - lens[j - 1]) * t) / m.length;
			if (std::none_of(m.glints.begin(), m.glints.end(), [at](float g) { return fabsf(g - at) < 0.04f; })) m.glints.push_back(at);
		}
	std::sort(m.glints.begin(), m.glints.end());
	return m;
}

struct Motifs {
	vector<Motif> weave;
	Motif swoop;
	Motifs() {
		weave.push_back(MakeMotif("0,0 C 25,30 55,30 80,0 C 105,-30 135,-30 160,0 C 175,18 195,20 210,12"));
		weave.push_back(MakeMotif("0,0 C 40,0 72,26 64,56 C 58,80 26,76 32,48 C 38,22 76,4 120,6"));
		weave.push_back(MakeMotif("0,0 C 40,-6 86,18 80,56 C 74,94 22,92 18,58 C 15,32 42,22 56,36 C 66,46 60,62 46,60 C 36,58 36,46 46,44 C 66,40 96,14 140,6"));
		weave.push_back(MakeMotif("0,0 C 20,26 56,30 76,0 C 96,-30 134,-28 134,0 C 134,28 96,30 76,0 C 60,-24 40,-30 30,-14 C 24,-4 60,4 170,4"));
		weave.push_back(MakeMotif("0,0 C 45,22 115,22 160,0", { 0.14f, 0.38f, 0.62f, 0.86f }));
		weave.push_back(MakeMotif("0,0 C 14,0 20,-2 24,-8 C 28,-16 46,-16 48,-8 C 50,2 34,8 28,2 C 24,-4 30,-12 40,-12 C 46,-12 50,-8 49,-2 "
		                          "C 48,4 38,6 34,2 C 33,0 40,-2 48,-2 L 50,72 C 56,62 74,56 72,36 C 71,26 66,22 62,18 C 76,10 96,2 120,2"));
		weave.push_back(MakeMotif("0,0 C 12,0 20,-6 26,-10 C 32,-14 44,-12 44,-4 C 44,6 30,8 26,2 C 22,-4 32,-10 40,-8 L 44,-2 L 46,66 "
		                          "C 62,70 80,74 96,78 L 94,8 C 92,-2 80,-2 78,6 C 76,14 90,16 94,8 C 100,0 112,-2 140,0"));
		weave.push_back(MakeMotif("0,0 C 40,0 70,50 100,50 C 124,50 128,20 108,14 C 86,8 70,40 92,58 C 110,72 140,30 170,10"));
		swoop = MakeMotif("0,0 C 60,0 90,-50 150,-50 C 210,-50 230,-10 300,-10");
	}
};

const Motifs &AllMotifs() {
	static Motifs *m = new Motifs();
	return *m;
}

struct SplitMix {
	uint64_t s;
	uint64_t next() {
		uint64_t z = (s += 0x9E3779B97F4A7C15ULL);
		z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ULL;
		z = (z ^ (z >> 27)) * 0x94D049BB133111EBULL;
		return z ^ (z >> 31);
	}
	int nextInt(int bound) { return (int)((next() >> 33) % bound); }
	float nextFloat() { return (next() >> 40) / (float)(1 << 24); }
};

#pragma mark - Composition

enum { kLeadIn, kPhrase, kBetween, kCoda };

struct Phrase { NSString *text; double start, end; vector<double> wordStarts; };
struct Script { vector<Phrase> phrases; double songEnd; };

struct Placement { const Motif *m; float x, y, scale; };
struct Geometry { InkPath path; vector<float> wordTaus, beads, glints; };

struct Section {
	int kind;
	double start, end;
	vector<double> keyT;
	vector<float> keyF, slopes;
	float length, minX, minY, maxX, maxY, fromX, fromY, toX, toY;
	vector<float> camera;
	bool hasMotifs;
	Geometry g;
};

struct Frame {
	int section = 0;
	float tau = 0, penX = 0, penY = 0, camX = 0, camY = 0;
	bool penDown = false;
	bool operator==(const Frame &o) const { return section == o.section && tau == o.tau && penX == o.penX && penY == o.penY && penDown == o.penDown && camX == o.camX && camY == o.camY; }
};

vector<float> MonotoneSlopes(const vector<double> &t, const vector<float> &f) {
	size_t n = t.size();
	vector<float> m(n);
	if (n < 2) return m;
	vector<float> d(n - 1);
	for (size_t i = 0; i + 1 < n; i++) d[i] = t[i + 1] - t[i] <= 0 ? 0 : (f[i + 1] - f[i]) / (t[i + 1] - t[i]);
	m[0] = d[0], m[n - 1] = d[n - 2];
	for (size_t i = 1; i + 1 < n; i++) m[i] = d[i - 1] <= 0 || d[i] <= 0 ? 0 : (d[i - 1] + d[i]) / 2;
	for (size_t i = 0; i + 1 < n; i++) {
		if (d[i] <= 0) { m[i] = m[i + 1] = 0; continue; }
		float a = m[i] / d[i], b = m[i + 1] / d[i], h = a * a + b * b;
		if (h > 9) {
			float k = 3 / sqrtf(h);
			m[i] = k * a * d[i], m[i + 1] = k * b * d[i];
		}
	}
	return m;
}

const float kViewWidth = 6.6f, kDiagX = 0.24f, kGapY = 0.55f, kLeadX = 0.8f, kLeadY = 0.45f, kMaxRow = 0.8f, kMaxBlock = 0.46f;
const float kChainLeadX = 0.12f, kChainLeadY = -0.2f, kPenSpeed = 0.9f;
const float kChainEntryX = 0.35f, kChainEntryY = 0.3f, kMotifGapX = 0.22f, kMotifDropMin = 0.12f, kMotifDropMax = 0.42f;
const float kFollowEase = 0.14f, kFollowConnector = 0.35f, kCameraStep = 0.2f, kCameraWindow = 3, kPenMargin = 0.1f;

class Composition {
public:
	float viewWidth = kViewWidth, viewHeight;
	vector<Section> sections;

	Composition(const Script &script, uint64_t seed, float aspect) : viewHeight(kViewWidth * std::clamp(aspect, 0.4f, 3.f)), seed(seed) {
		double songEnd = script.songEnd > 0 ? script.songEnd : script.phrases.empty() ? 240 : script.phrases.back().end + 12;
		PenPoint prevExit = { 0, 0, 0.94f, 0.34f };
		float prevLeft = 0, prevBottom = 0, prevAX = 0, prevAY = 0;
		bool hasPrev = false;
		double lastEnd = 0;
		for (auto &phrase : script.phrases) {
			PenPoint start = prevExit;
			float endX, endY;
			auto placements = chain(start, motifs((int)sections.size(), std::max(0.0, phrase.start - lastEnd), hasPrev), endX, endY);
			float left = hasPrev ? prevLeft + viewWidth * kDiagX : start.x + kLeadX, top = hasPrev ? prevBottom + kGapY : start.y + kLeadY;
			if (!placements.empty()) left = endX + kChainLeadX, top = endY + kChainLeadY;
			Layout layout = SetPhrase(phrase.text, left, top, viewWidth * kMaxRow, viewHeight * kMaxBlock);
			float anchorX = (layout.left + layout.right) / 2, anchorY = (layout.top + layout.bottom) / 2;
			const Placed *first = layout.first();
			PenPoint entry = first ? PenPoint{ first->entryX(), first->entryY(), first->g->ax, first->g->ay } : PenPoint{ layout.left, layout.top + kAscent, 1, 0 };
			float fromX = hasPrev ? prevAX : start.x + viewWidth * 0.36f, fromY = hasPrev ? prevAY : start.y + viewHeight * 0.3f;
			float gapY = hasPrev ? (prevBottom + layout.top) / 2 : layout.top - kGapY / 2;
			sections.push_back(between(hasPrev ? kBetween : kLeadIn, lastEnd, phrase.start, start, placements, &entry, gapY, fromX, fromY, anchorX, anchorY));
			sections.push_back(phraseSection(phrase, layout, anchorX, anchorY));
			const Placed *last = layout.last();
			prevExit = last ? PenPoint{ last->exitX(), last->exitY(), last->g->ex, last->g->ey } : entry;
			prevLeft = layout.left, prevBottom = layout.bottom, prevAX = anchorX, prevAY = anchorY;
			hasPrev = true;
			lastEnd = phrase.end;
		}
		PenPoint start = prevExit;
		double codaEnd = std::max(songEnd, lastEnd);
		float endX, endY;
		auto placements = chain(start, motifs((int)sections.size(), codaEnd - lastEnd, hasPrev), endX, endY);
		float fromX = hasPrev ? prevAX : start.x + viewWidth * 0.36f, fromY = hasPrev ? prevAY : start.y + viewHeight * 0.3f;
		float toX = placements.empty() ? fromX : endX - viewWidth * 0.12f, toY = placements.empty() ? fromY : endY - viewHeight * 0.05f;
		sections.push_back(between(kCoda, lastEnd, codaEnd, start, placements, nullptr, 0, fromX, fromY, toX, toY));
	}

	double cursorAt(double t) const {
		if (sections.empty() || t <= sections[0].start) return 0;
		int lo = 0, hi = (int)sections.size() - 1;
		while (lo < hi) {
			int mid = (lo + hi + 1) / 2;
			if (sections[mid].start <= t) lo = mid;
			else hi = mid - 1;
		}
		const Section &s = sections[lo];
		if (t >= s.end) return lo + 1;
		return lo + fraction(s, t);
	}

	void frameAt(double cursor, bool reduced, Frame &out) const {
		if (sections.empty()) return;
		int s = (int)floor(cursor);
		float f = cursor - s;
		if (s >= (int)sections.size()) s = (int)sections.size() - 1, f = 1;
		if (s < 0) s = 0, f = 0;
		const Section &sec = sections[s];
		const InkPath &path = sec.g.path;
		float tau = f * sec.length;
		out.section = s, out.tau = tau, out.penX = path.xAt(tau), out.penY = path.yAt(tau);
		out.penDown = path.inkAt(tau) && f > 0 && f < 1;
		if (reduced && sec.kind != kPhrase) {
			float pages = std::max(1.f, ceilf(hypotf(sec.toX - sec.fromX, sec.toY - sec.fromY) / (viewWidth * 0.45f)));
			f = floorf(f * pages + 0.5f) / pages;
		}
		camera(sec, f, out);
	}

private:
	uint64_t seed;

	float fraction(const Section &s, double t) const {
		auto &T = s.keyT;
		auto &F = s.keyF;
		if (t <= T[0]) return F[0];
		if (t >= T.back()) return F.back();
		size_t i = 0;
		while (i < T.size() - 2 && T[i + 1] <= t) i++;
		float span = T[i + 1] - T[i];
		if (span <= 0) return F[i + 1];
		float u = (t - T[i]) / span, u2 = u * u, u3 = u2 * u;
		float v = (2 * u3 - 3 * u2 + 1) * F[i] + (u3 - 2 * u2 + u) * span * s.slopes[i] + (-2 * u3 + 3 * u2) * F[i + 1] + (u3 - u2) * span * s.slopes[i + 1];
		return std::clamp(v, F[i], F[i + 1]);
	}

	void camera(const Section &s, float f, Frame &out) const {
		float cx = s.fromX, cy = s.fromY;
		if (s.kind != kPhrase) {
			float e = f * f * (3 - 2 * f);
			cx = s.fromX + (s.toX - s.fromX) * e, cy = s.fromY + (s.toY - s.fromY) * e;
			auto &c = s.camera;
			if (c.size() >= 4) {
				int n = (int)c.size() / 2;
				float at = f * (n - 1);
				int i = std::clamp((int)floorf(at), 0, n - 2);
				float u = at - i, sx = c[i * 2] + (c[i * 2 + 2] - c[i * 2]) * u, sy = c[i * 2 + 1] + (c[i * 2 + 3] - c[i * 2 + 1]) * u;
				float w;
				if (s.hasMotifs) {
					float io = std::min(f, 1 - f) / kFollowEase;
					w = io >= 1 ? 1 : io * io * (3 - 2 * io);
				} else w = kFollowConnector * sinf(M_PI * f);
				cx += (sx - cx) * w, cy += (sy - cy) * w;
			}
		}
		float mx = viewWidth * (0.5f - kPenMargin), my = viewHeight * (0.5f - kPenMargin);
		out.camX = std::clamp(cx, out.penX - mx, out.penX + mx);
		out.camY = std::clamp(cy, out.penY - my, out.penY + my);
	}

	vector<std::pair<const Motif *, float>> motifs(int index, double duration, bool afterPhrase) const {
		vector<std::pair<const Motif *, float>> out;
		float budget = duration * kPenSpeed - (afterPhrase ? 2.6f : 1.4f);
		if (budget < 0.8f) return out;
		auto &lib = AllMotifs();
		SplitMix r = { seed ^ ((uint64_t)index * 0x9E3779B97F4A7C15ULL) };
		float used = 0;
		const Motif *prev = nullptr;
		while (used < budget && out.size() < 400) {
			const Motif *m = &lib.swoop;
			if (out.size() % 6 != 5) do m = &lib.weave[r.nextInt((int)lib.weave.size())];
				while (m == prev);
			float scale = 0.85f + r.nextFloat() * 0.3f;
			out.push_back({ m, scale });
			used += m->length * scale + 0.35f;
			prev = m;
		}
		return out;
	}

	vector<Placement> chain(PenPoint start, const vector<std::pair<const Motif *, float>> &ms, float &endX, float &endY) const {
		vector<Placement> out;
		endX = start.x, endY = start.y;
		if (ms.empty()) return out;
		SplitMix r = { seed ^ 0x5DEECE66DULL ^ (uint64_t)(int64_t)(start.x * 1000) };
		float x = start.x + kChainEntryX, y = start.y + kChainEntryY;
		for (auto &[m, scale] : ms) {
			out.push_back({ m, x, y, scale });
			x += m->width() * scale + kMotifGapX;
			y += m->exitY() * scale + kMotifDropMin + r.nextFloat() * (kMotifDropMax - kMotifDropMin);
		}
		endX = x - kMotifGapX, endY = y;
		return out;
	}

	Section phraseSection(const Phrase &phrase, const Layout &layout, float ax, float ay) const {
		Section s = {};
		s.kind = kPhrase, s.start = phrase.start, s.end = phrase.end;
		s.g = buildPhrase(layout);
		s.length = s.g.path.length();
		auto &w = phrase.wordStarts;
		if (s.length > 0 && s.g.wordTaus.size() == w.size() && !w.empty()) {
			s.keyT = w, s.keyT.push_back(phrase.end);
			for (float t : s.g.wordTaus) s.keyF.push_back(t / s.length);
			s.keyF.push_back(1);
		} else s.keyT = { phrase.start, phrase.end }, s.keyF = { 0, 1 };
		s.slopes = MonotoneSlopes(s.keyT, s.keyF);
		bounds(s);
		s.fromX = s.toX = ax, s.fromY = s.toY = ay;
		return s;
	}

	Section between(int kind, double start, double end, PenPoint from, const vector<Placement> &ps, const PenPoint *to, float gapY, float fx, float fy, float tx, float ty) const {
		Section s = {};
		s.kind = kind, s.start = start, s.end = std::max(start, end);
		s.g = buildBetween(from, ps, to, gapY);
		s.length = s.g.path.length();
		s.keyT = { s.start, s.end }, s.keyF = { 0, 1 };
		s.slopes = MonotoneSlopes(s.keyT, s.keyF);
		bounds(s);
		s.fromX = fx, s.fromY = fy, s.toX = tx, s.toY = ty;
		s.camera = smoothed(s.g.path);
		s.hasMotifs = !ps.empty();
		return s;
	}

	static void bounds(Section &s) { s.minX = s.g.path.minX, s.minY = s.g.path.minY, s.maxX = s.g.path.maxX, s.maxY = s.g.path.maxY; }

	vector<float> smoothed(const InkPath &p) const {
		float length = p.length();
		if (p.count() < 2 || length <= 0) return {};
		int n = std::clamp((int)ceilf(length / kCameraStep) + 1, 2, 2000), half = std::max(1, (int)(kCameraWindow / kCameraStep / 2));
		vector<float> raw(n * 2), out(n * 2);
		for (int i = 0; i < n; i++) {
			float t = length * i / (n - 1);
			raw[i * 2] = p.xAt(t), raw[i * 2 + 1] = p.yAt(t);
		}
		for (int i = 0; i < n; i++) {
			float sx = 0, sy = 0;
			int c = 0;
			for (int j = std::max(0, i - half); j <= std::min(n - 1, i + half); j++) sx += raw[j * 2], sy += raw[j * 2 + 1], c++;
			out[i * 2] = sx / c, out[i * 2 + 1] = sy / c;
		}
		return out;
	}

	Geometry buildPhrase(const Layout &layout) const {
		Builder b;
		Geometry g;
		g.wordTaus.resize(layout.words.size());
		bool hasExit = false;
		PenPoint exit = {};
		int lastRow = -1;
		for (size_t w = 0; w < layout.words.size(); w++) {
			auto &word = layout.words[w];
			if (word.glyphs.empty()) { g.wordTaus[w] = b.time(); continue; }
			const Placed &first = word.glyphs.front();
			if (!hasExit) b.moveTo(first.entryX(), first.entryY());
			else if (word.row == lastRow) b.connect(exit, first.entryX(), first.entryY(), first.g->ax, first.g->ay, kHair);
			else b.moveTo(first.entryX(), first.entryY());
			g.wordTaus[w] = b.time();
			lastRow = word.row;
			const Placed *prev = nullptr;
			for (auto &pl : word.glyphs) {
				if (prev) {
					if (prev->g->joins && pl.g->joins) b.connect({ prev->exitX(), prev->exitY(), prev->g->ex, prev->g->ey }, pl.entryX(), pl.entryY(), pl.g->ax, pl.g->ay, kLetter);
					else b.moveTo(pl.entryX(), pl.entryY());
				}
				for (auto &st : pl.g->strokes) b.stroke(st.p, pl.x, pl.baseline, pl.scale, kLetter);
				b.moveTo(pl.exitX(), pl.exitY());
				prev = &pl;
			}
			const Placed &last = word.glyphs.back();
			exit = { last.exitX(), last.exitY(), last.g->ex, last.g->ey };
			hasExit = true;
		}
		g.path = b.build();
		return g;
	}

	static float along(const vector<float> &p, float f, int axis) {
		float total = 0;
		for (size_t i = 2; i < p.size(); i += 2) total += hypotf(p[i] - p[i - 2], p[i + 1] - p[i - 1]);
		float target = total * f;
		for (size_t i = 2; i < p.size(); i += 2) {
			float l = hypotf(p[i] - p[i - 2], p[i + 1] - p[i - 1]);
			if (target <= l || i == p.size() - 2) {
				float t = l > 0 ? std::clamp(target / l, 0.f, 1.f) : 0;
				return p[i - 2 + axis] + (p[i + axis] - p[i - 2 + axis]) * t;
			}
			target -= l;
		}
		return p[axis];
	}

	Geometry buildBetween(PenPoint start, const vector<Placement> &ps, const PenPoint *end, float gapY) const {
		Builder b;
		Geometry g;
		b.moveTo(start.x, start.y);
		PenPoint pen = start;
		for (auto &m : ps) {
			b.connect(pen, m.x, m.y, 1, 0, kFlourish);
			float t0 = b.time();
			auto &p = m.m->p;
			for (size_t i = 2; i < p.size(); i += 2) b.lineTo(m.x + p[i] * m.scale, m.y + p[i + 1] * m.scale, kFlourish);
			float span = b.time() - t0;
			for (float f : m.m->beads) g.beads.insert(g.beads.end(), { t0 + span * f, m.x + along(p, f, 0) * m.scale, m.y + along(p, f, 1) * m.scale });
			for (float f : m.m->glints) g.glints.insert(g.glints.end(), { t0 + span * f, m.x + along(p, f, 0) * m.scale, m.y + along(p, f, 1) * m.scale });
			size_t n = p.size();
			float dx = p[n - 2] - p[n - 4], dy = p[n - 1] - p[n - 3], l = hypotf(dx, dy);
			if (l <= 0) l = 1;
			pen = { b.x(), b.y(), dx / l, dy / l };
		}
		if (end) b.route(pen, *end, gapY);
		else {
			float x = pen.x, y = pen.y;
			b.cubicTo(x + pen.dx * 0.3f, y + pen.dy * 0.3f, x + 0.55f, y + 0.05f, x + 0.5f, y - 0.12f, kFlourish);
			b.cubicTo(x + 0.46f, y - 0.24f, x + 0.3f, y - 0.2f, x + 0.36f, y - 0.08f, kFlourish);
		}
		g.path = b.build();
		return g;
	}
};

#pragma mark - Time

struct Clock {
	double pos = 0, last = NAN;
	bool jumped = false;
	double update(double frame, double reported, bool advancing) {
		if (std::isnan(last)) {
			last = frame, pos = reported, jumped = true;
			return pos;
		}
		double dt = std::clamp(frame - last, 0.0, 1.0);
		last = frame;
		if (!advancing) {
			jumped = fabs(reported - pos) > 0.3, pos = reported;
			return pos;
		}
		double predicted = pos + dt, error = reported - predicted;
		if (fabs(error) > 0.3) {
			jumped = true, pos = reported;
			return pos;
		}
		jumped = false;
		double limit = dt * 0.08;
		pos = predicted + std::clamp(error * (1 - exp(-dt / 0.4)), -limit, limit);
		return pos;
	}
};

struct Playhead {
	double shown = 0, from = 0, startT = 0, dur = 0, lastTarget = NAN;
	bool travelling = false;
	double update(double target, double now, bool jumped, bool reduced) {
		if (std::isnan(lastTarget)) shown = lastTarget = target, travelling = false;
		bool jump = jumped || fabs(target - lastTarget) > 0.35;
		lastTarget = target;
		if (reduced) {
			travelling = false;
			return shown = target;
		}
		if (jump && fabs(target - shown) > 1e-4) {
			from = shown, startT = now, dur = std::min(0.9, 0.28 + fabs(target - shown) * 0.06), travelling = true;
		}
		if (!travelling) return shown = target;
		double u = std::clamp((now - startT) / dur, 0.0, 1.0);
		if (u >= 1) {
			travelling = false;
			return shown = target;
		}
		return shown = from + (target - from) * (1 - pow(1 - u, 3));
	}
};

}

#pragma mark - View

@interface RLInkSection : NSObject {
@public
	CAShapeLayer *glow[2], *ink[4];
	float revealed;
}
@end
@implementation RLInkSection
@end

static CAShapeLayer *RLStrokeLayer(CALayer *into, CGFloat width) {
	CAShapeLayer *l = [CAShapeLayer layer];
	l.fillColor = nil;
	l.lineCap = kCALineCapRound;
	l.lineJoin = kCALineJoinRound;
	l.lineWidth = width;
	l.contentsScale = UIScreen.mainScreen.scale;
	[into addSublayer:l];
	return l;
}

static CGColorRef RLWhite(CGFloat a) { return [UIColor colorWithWhite:1 alpha:a].CGColor; }

static const CGFloat kLetterW = 2.3, kFlourishW = 1.8, kHairW = 1.3, kPenR = 2.7, kPenGlowR = 12, kBeadR = 2, kGlintR = 5;
static const CGFloat kGlowWidths[] = { 4.4, 2.2 }, kGlowLight[] = { 0.055, 0.14 };
static const float kWetSpan = 0.14f, kGlintSpan = 0.9f, kBeadSpan = 0.7f, kShimmerSpan = 1.1f, kShimmerWindow = 0.35f;

@interface RLInkView : UIView <RLStage>
@end

@implementation RLInkView {
	std::shared_ptr<Composition> _comp;
	Clock _clock;
	Playhead _playhead;
	Frame _frame;
	BOOL _drawn;
	CALayer *_paper, *_glowRoot, *_lineRoot;
	NSMutableDictionary<NSNumber *, RLInkSection *> *_secs;
	CAShapeLayer *_beads, *_sparkFill, *_wet, *_shimmer, *_glint, *_pen, *_penCore;
	CALayer *_penGlow;
	CGFloat _scale;
}

- (instancetype)initWithLines:(NSArray<RLLine *> *)lines frame:(CGRect)frame duration:(double)duration key:(NSString *)key {
	if (!(self = [super initWithFrame:frame])) return nil;
	self.userInteractionEnabled = NO;
	_secs = [NSMutableDictionary dictionary];
	_paper = [CALayer layer];
	[self.layer addSublayer:_paper];
	_glowRoot = [CALayer layer];
	_lineRoot = [CALayer layer];
	[_paper addSublayer:_glowRoot];
	[_paper addSublayer:_lineRoot];
	_beads = [CAShapeLayer layer];
	_beads.fillColor = RLWhite(0.76);
	_sparkFill = [CAShapeLayer layer];
	_sparkFill.fillColor = RLWhite(1);
	for (CALayer *l in @[ _beads, _sparkFill ]) [_paper addSublayer:l];
	_wet = RLStrokeLayer(_paper, kFlourishW);
	_shimmer = RLStrokeLayer(_paper, kLetterW);
	_glint = RLStrokeLayer(_paper, kHairW);
	for (CAShapeLayer *l in @[ _wet, _shimmer, _glint ]) l.strokeColor = RLWhite(1);
	_penGlow = [CALayer layer];
	CGFloat r = kPenGlowR;
	UIImage *glow = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(r * 2, r * 2)] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
		CGFloat comps[] = { 1, 1, 1, 0.46, 1, 1, 1, 0.14, 1, 1, 1, 0 }, locs[] = { 0, 0.45, 1 };
		CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
		CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, 3);
		CGContextDrawRadialGradient(ctx.CGContext, g, CGPointMake(r, r), 0, CGPointMake(r, r), r, 0);
		CGGradientRelease(g);
		CGColorSpaceRelease(cs);
	}];
	_penGlow.contents = (id)glow.CGImage;
	_penGlow.contentsScale = glow.scale;
	_penGlow.bounds = CGRectMake(0, 0, r * 2, r * 2);
	_pen = [CAShapeLayer layer];
	CGPathRef pen = CGPathCreateWithEllipseInRect(CGRectMake(-kPenR, -kPenR, kPenR * 2, kPenR * 2), NULL);
	_pen.path = pen;
	CGPathRelease(pen);
	_penCore = [CAShapeLayer layer];
	pen = CGPathCreateWithEllipseInRect(CGRectMake(-kPenR * 0.55, -kPenR * 0.55, kPenR * 1.1, kPenR * 1.1), NULL);
	_penCore.path = pen;
	CGPathRelease(pen);
	_penCore.fillColor = RLWhite(1);
	for (CALayer *l in @[ _penGlow, _pen, _penCore ]) l.hidden = YES, [_paper addSublayer:l];

	Script script = { {}, duration };
	for (NSUInteger i = 0; i < lines.count; i++) {
		RLLine *l = lines[i];
		double next = i + 1 < lines.count && lines[i + 1].start > l.start ? lines[i + 1].start : INFINITY, end;
		NSArray<RLSyl *> *words = RLUnits(l, next, NO, &end);
		if (!words.count) continue;
		Phrase p = { [[words valueForKey:@"text"] componentsJoinedByString:@" "], l.start, end, {} };
		for (RLSyl *w in words) p.wordStarts.push_back(w.start);
		script.phrases.push_back(p);
	}
	std::stable_sort(script.phrases.begin(), script.phrases.end(), [](const Phrase &a, const Phrase &b) { return a.start < b.start; });
	for (size_t k = 0; k + 1 < script.phrases.size(); k++) {
		Phrase &a = script.phrases[k];
		double b = script.phrases[k + 1].start, last = a.wordStarts.back();
		if (b - a.end < 0.24) a.end = std::max(std::min(std::max(last + (a.end - last) / 2, b - 0.24), b), last);
		if (a.end > b) a.end = std::max(b, a.start);
		for (double &w : a.wordStarts) w = std::min(w, a.end);
	}
	uint64_t seed = 0xCBF29CE484222325ULL;
	for (NSUInteger i = 0; i < key.length; i++) seed = (seed ^ [key characterAtIndex:i]) * 0x100000001B3ULL;
	float aspect = frame.size.width > 0 ? floorf(frame.size.height / frame.size.width * 50) / 50 : 1;
	__weak RLInkView *weakSelf = self;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		auto comp = std::make_shared<Composition>(script, seed, aspect);
		dispatch_async(dispatch_get_main_queue(), ^{
			RLInkView *s = weakSelf;
			if (s) s->_comp = comp;
		});
	});
	return self;
}

static void RLAddRun(CGMutablePathRef p, int &at, int i, float x0, float y0, float x1, float y1, CGFloat sc) {
	if (at != i) CGPathMoveToPoint(p, NULL, x0 * sc, y0 * sc);
	CGPathAddLineToPoint(p, NULL, x1 * sc, y1 * sc);
	at = i + 1;
}

static void RLWindow(const InkPath &path, float from, float to, CGFloat sc, int only, CGMutablePathRef kinds[4], CGMutablePathRef all) {
	if (path.count() < 2 || to <= 0) return;
	from = std::max(from, 0.f);
	int a = path.segmentAt(from), b = path.segmentAt(std::min(to, path.length()));
	int at[4] = { -1, -1, -1, -1 }, atAll = -1;
	for (int i = a; i <= b; i++) {
		uint8_t k = path.kinds[i];
		if (k == kLift || (only && k != only)) continue;
		float f0 = i == a ? path.fractionIn(i, from) : 0, f1 = i == b ? path.fractionIn(i, to) : 1;
		if (f1 <= f0) continue;
		float dx = path.xs[i + 1] - path.xs[i], dy = path.ys[i + 1] - path.ys[i];
		float x0 = path.xs[i] + dx * f0, y0 = path.ys[i] + dy * f0, x1 = path.xs[i] + dx * f1, y1 = path.ys[i] + dy * f1;
		if (kinds) RLAddRun(kinds[k], at[k], i, x0, y0, x1, y1, sc);
		if (all) RLAddRun(all, atAll, i, x0, y0, x1, y1, sc);
	}
}

- (void)reveal:(RLInkSection *)s path:(const InkPath &)path to:(float)tau {
	if (s->revealed == tau) return;
	s->revealed = tau;
	CGMutablePathRef kinds[4], all = CGPathCreateMutable();
	for (int k = 0; k < 4; k++) kinds[k] = CGPathCreateMutable();
	RLWindow(path, 0, tau, _scale, 0, kinds, all);
	for (int k = 1; k < 4; k++) s->ink[k].path = kinds[k];
	s->glow[0].path = s->glow[1].path = all;
	for (int k = 0; k < 4; k++) CGPathRelease(kinds[k]);
	CGPathRelease(all);
}

- (RLInkSection *)open:(int)i {
	RLInkSection *s = _secs[@(i)];
	if (s) return s;
	s = [RLInkSection new];
	s->revealed = -1;
	for (int k = 0; k < 2; k++) s->glow[k] = RLStrokeLayer(_glowRoot, 0);
	s->ink[kLetter] = RLStrokeLayer(_lineRoot, kLetterW);
	s->ink[kHair] = RLStrokeLayer(_lineRoot, kHairW);
	s->ink[kFlourish] = RLStrokeLayer(_lineRoot, kFlourishW);
	_secs[@(i)] = s;
	return s;
}

- (void)close:(NSNumber *)i {
	RLInkSection *s = _secs[i];
	for (int k = 0; k < 2; k++) [s->glow[k] removeFromSuperlayer];
	for (int k = 1; k < 4; k++) [s->ink[k] removeFromSuperlayer];
	[_secs removeObjectForKey:i];
}

- (void)tick:(double)t playing:(BOOL)playing {
	if (!_comp || self.bounds.size.width <= 0) return;
	const Composition &c = *_comp;
	BOOL reduced = UIAccessibilityIsReduceMotionEnabled();
	double now = CACurrentMediaTime(), at = _clock.update(now, t, playing);
	_playhead.update(c.cursorAt(at), now, _clock.jumped && _drawn, reduced);
	Frame f;
	c.frameAt(_playhead.shown, reduced, f);
	CGSize size = self.bounds.size;
	CGFloat scale = size.width / c.viewWidth;
	if (_drawn && f == _frame && scale == _scale) return;
	if (scale != _scale) {
		for (RLInkSection *s in _secs.allValues) s->revealed = -1;
		_scale = scale;
	}
	_frame = f;
	_drawn = YES;
	[self draw:c];
}

- (void)draw:(const Composition &)c {
	const Frame &f = _frame;
	CGFloat sc = _scale;
	CGSize size = self.bounds.size;
	float viewH = size.height / sc, left = f.camX - c.viewWidth / 2, top = f.camY - viewH / 2, right = left + c.viewWidth, bottom = top + viewH;
	auto &secs = c.sections;
	int s = f.section;
	[CATransaction begin];
	[CATransaction setDisableActions:YES];
	_paper.frame = self.bounds;
	_paper.sublayerTransform = CATransform3DMakeTranslation(-left * sc, -top * sc, 0);
	int currentPhrase = -1;
	for (int i = s; i >= 0; i--)
		if (secs[i].kind == kPhrase && (i < s || f.tau > 0)) { currentPhrase = i; break; }
	NSMutableSet<NSNumber *> *keep = [NSMutableSet set];
	for (int i = std::max(0, s - 4); i <= s; i++) {
		const Section &sec = secs[i];
		if (i != s && (sec.maxX < left - 0.2f || sec.minX > right + 0.2f || sec.maxY < top - 0.2f || sec.minY > bottom + 0.2f)) continue;
		[keep addObject:@(i)];
		RLInkSection *ls = [self open:i];
		[self reveal:ls path:sec.g.path to:i < s ? INFINITY : f.tau];
		bool phrase = sec.kind == kPhrase, current = i == currentPhrase, recent = i >= s - 1, lit = phrase ? current : recent;
		for (int k = 0; k < 2; k++) {
			ls->glow[k].lineWidth = (phrase ? kLetterW : kFlourishW) * kGlowWidths[k];
			ls->glow[k].strokeColor = RLWhite(kGlowLight[k] * (lit ? 1 : 0.55) * (phrase ? 1 : 0.9));
		}
		ls->ink[kLetter].strokeColor = RLWhite(current ? 1 : 0.5);
		ls->ink[kHair].strokeColor = RLWhite(current ? 0.34 : 0.2);
		ls->ink[kFlourish].strokeColor = RLWhite(recent ? 0.76 : 0.36);
	}
	for (NSNumber *i in _secs.allKeys)
		if (![keep containsObject:i]) [self close:i];

	CGMutablePathRef beads = CGPathCreateMutable(), spark = CGPathCreateMutable(), glint = CGPathCreateMutable();
	for (int i = std::max(0, s - 1); i <= s; i++) {
		auto &b = secs[i].g.beads;
		float reveal = i < s ? INFINITY : f.tau;
		int latest = -1;
		for (size_t j = 0; j < b.size() / 3; j++)
			if (b[j * 3] <= reveal) latest = (int)j;
		for (int j = 0; j <= latest; j++) {
			CGRect r = CGRectMake((b[j * 3 + 1]) * sc - kBeadR, b[j * 3 + 2] * sc - kBeadR, kBeadR * 2, kBeadR * 2);
			CGPathAddEllipseInRect(j == latest && reveal - b[j * 3] < kBeadSpan ? spark : beads, NULL, r);
		}
	}
	const Section &sec = secs[s];
	BOOL reduced = UIAccessibilityIsReduceMotionEnabled();
	CGMutablePathRef shimmer = CGPathCreateMutable(), wet = CGPathCreateMutable();
	if (!reduced) {
		auto &g = sec.g.glints;
		for (size_t j = 0; j < g.size() / 3; j++) {
			float age = f.tau - g[j * 3];
			if (age < 0 || age > kGlintSpan) continue;
			float k = 1 - age / kGlintSpan;
			CGFloat r = kGlintR * (0.4 + 0.6 * k), x = g[j * 3 + 1] * sc, y = g[j * 3 + 2] * sc;
			CGPathMoveToPoint(glint, NULL, x - r, y), CGPathAddLineToPoint(glint, NULL, x + r, y);
			CGPathMoveToPoint(glint, NULL, x, y - r), CGPathAddLineToPoint(glint, NULL, x, y + r);
			CGPathAddEllipseInRect(spark, NULL, CGRectMake(x - kBeadR * k, y - kBeadR * k, kBeadR * 2 * k, kBeadR * 2 * k));
		}
		if (sec.kind != kPhrase && s > 0 && secs[s - 1].kind == kPhrase && f.tau < kShimmerSpan && !secs[s - 1].g.wordTaus.empty()) {
			const InkPath &p = secs[s - 1].g.path;
			float from = secs[s - 1].g.wordTaus.back(), head = from + (p.length() - from + kShimmerWindow) * (f.tau / kShimmerSpan);
			RLWindow(p, head - kShimmerWindow, head, sc, kLetter, NULL, shimmer);
		}
		if (f.penDown) RLWindow(sec.g.path, f.tau - kWetSpan, f.tau, sc, 0, NULL, wet);
	}
	_beads.path = beads, _sparkFill.path = spark, _glint.path = glint, _shimmer.path = shimmer, _wet.path = wet;
	for (CGMutablePathRef p : { beads, spark, glint, shimmer, wet }) CGPathRelease(p);

	BOOL pen = f.penDown || (f.tau > 0 && f.tau < sec.length);
	CGPoint at = CGPointMake(f.penX * sc, f.penY * sc);
	_pen.hidden = !pen;
	_penGlow.hidden = _penCore.hidden = !pen || reduced;
	_pen.fillColor = RLWhite(f.penDown ? 1 : 0.76);
	_pen.position = _penCore.position = _penGlow.position = at;
	[CATransaction commit];
}
@end

UIView<RLStage> *RLInkMake(NSArray<RLLine *> *lines, CGRect frame, double duration, NSString *key) {
	return [[RLInkView alloc] initWithLines:lines frame:frame duration:duration key:key];
}
