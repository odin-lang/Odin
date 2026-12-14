// The "com" calling convention: Odin calls the methods of an interface C++ implements, and
// C++ calls the methods of one Odin implements. A method is a virtual member function, as
// COM declares one with STDMETHODCALLTYPE: `__stdcall` with MSVC, nothing elsewhere.
//
// MSVC returns any struct, union, or array from a method through a hidden pointer it passes
// after `this`, even a small one, and the callee returns that pointer. Elsewhere the Itanium
// C++ ABI returns them as C does.
//
// `com.odin` has the same interface and the same formulas.

#if defined(_MSC_VER)
	#include <xmmintrin.h>
	#define STDMETHODCALLTYPE __stdcall
	#define NOVTABLE          __declspec(novtable)
	typedef __m128 V4;
#else
	#define STDMETHODCALLTYPE
	#define NOVTABLE
	typedef float V4 __attribute__((vector_size(16)));
#endif

struct S1  { unsigned char a; };
struct S4  { int a; };
struct S8  { int a, b; };
struct F2  { float x, y; };
struct D1  { double x; };
struct F3  { float x, y, z; };
struct S16 { long long a, b; };
struct S20 { int a, b, c, d, e; };
struct S40 { double a, b, c, d, e; };
union  U8  { long long i; double d; };

#if defined(_MSC_VER)
// Odin types C has no name for, which MSVC returns as the struct each stands for
struct E0  { };             // struct{}
struct A3  { int v[3]; };   // [3]i32
struct C8  { float re, im; }; // complex64
struct M4  { float m[4]; }; // matrix[2, 2]f32
#endif

// Not pure: an abstract class's vtable would need `__cxa_pure_virtual` or `_purecall`
struct NOVTABLE IComTest {
	virtual S1        STDMETHODCALLTYPE get_s1 (int seed) { return {}; }
	virtual S4        STDMETHODCALLTYPE get_s4 (int seed) { return {}; }
	virtual S8        STDMETHODCALLTYPE get_s8 (int seed) { return {}; }
	virtual F2        STDMETHODCALLTYPE get_f2 (int seed) { return {}; }
	virtual D1        STDMETHODCALLTYPE get_d1 (int seed) { return {}; }
	virtual F3        STDMETHODCALLTYPE get_f3 (int seed) { return {}; }
	virtual S16       STDMETHODCALLTYPE get_s16(int seed) { return {}; }
	virtual S20       STDMETHODCALLTYPE get_s20(int seed) { return {}; }
	virtual S40       STDMETHODCALLTYPE get_s40(int seed) { return {}; }
	virtual U8        STDMETHODCALLTYPE get_u8 (int seed) { return {}; }
	virtual V4        STDMETHODCALLTYPE get_v4 (float seed) { return V4{}; }
	virtual int       STDMETHODCALLTYPE get_i32(int seed) { return 0; }
	virtual long long STDMETHODCALLTYPE get_i64(int seed) { return 0; }
	virtual float     STDMETHODCALLTYPE get_f32(float seed) { return 0; }
	virtual double    STDMETHODCALLTYPE get_f64(double seed) { return 0; }
	virtual void *    STDMETHODCALLTYPE get_ptr(void *p) { return 0; }
	// every kind of argument after the hidden pointer: registers, the stack, by reference
	virtual S20       STDMETHODCALLTYPE mixed  (int a, float b, double c, S16 d, long long e, float f) { return {}; }
	virtual int       STDMETHODCALLTYPE sum    (S8 a, F3 b, S40 c) { return 0; }
	virtual void      STDMETHODCALLTYPE set    (int value) {}
	virtual int       STDMETHODCALLTYPE get    () { return 0; }
#if defined(_MSC_VER)
	virtual E0        STDMETHODCALLTYPE get_e0 (int seed) { return {}; }
	virtual A3        STDMETHODCALLTYPE get_a3 (int seed) { return {}; }
	virtual C8        STDMETHODCALLTYPE get_c8 (int seed) { return {}; }
	virtual M4        STDMETHODCALLTYPE get_m4 (int seed) { return {}; }
#endif
};

static V4 make_v4(float s) {
	V4 v;
#if defined(_MSC_VER)
	v = _mm_setr_ps(s, s+1, s+2, s+3);
#else
	v = V4{s, s+1, s+2, s+3};
#endif
	return v;
}

static float v4_at(V4 v, int i) {
#if defined(_MSC_VER)
	return v.m128_f32[i];
#else
	return v[i];
#endif
}

struct ComTest : IComTest {
	int value = 0;

	S1        STDMETHODCALLTYPE get_s1 (int seed) override { return {(unsigned char)(seed+1)}; }
	S4        STDMETHODCALLTYPE get_s4 (int seed) override { return {seed+2}; }
	S8        STDMETHODCALLTYPE get_s8 (int seed) override { return {seed+3, seed*2}; }
	F2        STDMETHODCALLTYPE get_f2 (int seed) override { return {(float)seed+0.5f, (float)seed*2}; }
	D1        STDMETHODCALLTYPE get_d1 (int seed) override { return {(double)seed+0.25}; }
	F3        STDMETHODCALLTYPE get_f3 (int seed) override { return {(float)seed, (float)seed+1, (float)seed+2}; }
	S16       STDMETHODCALLTYPE get_s16(int seed) override { return {seed+4, (long long)seed<<33}; }
	S20       STDMETHODCALLTYPE get_s20(int seed) override { return {seed, seed+1, seed+2, seed+3, seed+4}; }
	S40       STDMETHODCALLTYPE get_s40(int seed) override { return {(double)seed, seed+0.5, seed+1.5, seed+2.5, seed+3.5}; }
	U8        STDMETHODCALLTYPE get_u8 (int seed) override { U8 u; u.i = (long long)seed*1000003; return u; }
	V4        STDMETHODCALLTYPE get_v4 (float seed) override { return make_v4(seed); }
	int       STDMETHODCALLTYPE get_i32(int seed) override { return seed*7; }
	long long STDMETHODCALLTYPE get_i64(int seed) override { return (long long)seed<<40; }
	float     STDMETHODCALLTYPE get_f32(float seed) override { return seed*0.5f; }
	double    STDMETHODCALLTYPE get_f64(double seed) override { return seed*0.25; }
	void *    STDMETHODCALLTYPE get_ptr(void *p) override { return (char *)p + 8; }
	S20       STDMETHODCALLTYPE mixed  (int a, float b, double c, S16 d, long long e, float f) override {
		return {a, (int)b, (int)c, (int)(d.a+d.b), (int)e + (int)f};
	}
	int       STDMETHODCALLTYPE sum    (S8 a, F3 b, S40 c) override {
		return a.a + a.b + (int)(b.x + b.y + b.z) + (int)(c.a + c.b + c.c + c.d + c.e);
	}
	void      STDMETHODCALLTYPE set    (int v) override { value = v; }
	int       STDMETHODCALLTYPE get    () override { return value; }
#if defined(_MSC_VER)
	E0        STDMETHODCALLTYPE get_e0 (int seed) override { value = seed; return {}; }
	A3        STDMETHODCALLTYPE get_a3 (int seed) override { return {{seed, seed+1, seed+2}}; }
	C8        STDMETHODCALLTYPE get_c8 (int seed) override { return {(float)seed, (float)-seed}; }
	M4        STDMETHODCALLTYPE get_m4 (int seed) override { return {{(float)seed, (float)seed+1, (float)seed+2, (float)seed+3}}; }
#endif
};

// constant initialisation: no constructor runs, so no C++ runtime is needed
static constinit ComTest cpp_object;

extern "C" IComTest *com_cpp_object(void) {
	return &cpp_object;
}

// Calls every method of `obj`, which Odin implements, and returns the number of wrong results
extern "C" int com_check_object(IComTest *obj) {
	int failures = 0;
	#define CHECK(x) failures += (x) ? 0 : 1

	{ S1  r = obj->get_s1(10);  CHECK(r.a == 11); }
	{ S4  r = obj->get_s4(10);  CHECK(r.a == 12); }
	{ S8  r = obj->get_s8(10);  CHECK(r.a == 13 && r.b == 20); }
	{ F2  r = obj->get_f2(10);  CHECK(r.x == 10.5f && r.y == 20.0f); }
	{ D1  r = obj->get_d1(10);  CHECK(r.x == 10.25); }
	{ F3  r = obj->get_f3(10);  CHECK(r.x == 10 && r.y == 11 && r.z == 12); }
	{ S16 r = obj->get_s16(10); CHECK(r.a == 14 && r.b == 10ll<<33); }
	{ S20 r = obj->get_s20(10); CHECK(r.a == 10 && r.b == 11 && r.c == 12 && r.d == 13 && r.e == 14); }
	{ S40 r = obj->get_s40(10); CHECK(r.a == 10 && r.b == 10.5 && r.c == 11.5 && r.d == 12.5 && r.e == 13.5); }
	{ U8  r = obj->get_u8(10);  CHECK(r.i == 10000030); }
	{ V4  r = obj->get_v4(10);  CHECK(v4_at(r, 0) == 10 && v4_at(r, 1) == 11 && v4_at(r, 2) == 12 && v4_at(r, 3) == 13); }
	CHECK(obj->get_i32(10) == 70);
	CHECK(obj->get_i64(10) == 10ll<<40);
	CHECK(obj->get_f32(10) == 5.0f);
	CHECK(obj->get_f64(10) == 2.5);
	{ char buf[16]; CHECK(obj->get_ptr(buf) == buf+8); }
	{
		S20 r = obj->mixed(1, 2.0f, 3.0, S16{4, 5}, 6, 7.0f);
		CHECK(r.a == 1 && r.b == 2 && r.c == 3 && r.d == 9 && r.e == 13);
	}
	CHECK(obj->sum(S8{1, 2}, F3{3, 4, 5}, S40{6, 7, 8, 9, 10}) == 55);
	obj->set(42);
	CHECK(obj->get() == 42);
#if defined(_MSC_VER)
	obj->get_e0(99);
	CHECK(obj->get() == 99);
	{ A3 r = obj->get_a3(10); CHECK(r.v[0] == 10 && r.v[1] == 11 && r.v[2] == 12); }
	{ C8 r = obj->get_c8(10); CHECK(r.re == 10 && r.im == -10); }
	{ M4 r = obj->get_m4(10); CHECK(r.m[0] == 10 && r.m[1] == 11 && r.m[2] == 12 && r.m[3] == 13); }

	// The callee returns the hidden pointer, and MSVC callers read the result through it.
	// A method seen as the C function it is: `S4 *get_s4(IComTest *this, S4 *result, int seed)`.
	{
		typedef S4 *(STDMETHODCALLTYPE *Get_S4)(IComTest *, S4 *, int);
		Get_S4 get_s4 = (Get_S4)(*(void ***)obj)[1];
		S4 result = {};
		S4 *returned = get_s4(obj, &result, 10);
		CHECK(returned == &result && result.a == 12);
	}
#endif

	#undef CHECK
	return failures;
}
