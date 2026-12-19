// `#unroll` over an #soa array needs a count unless it is an `#soa[N]T`, and `&x` is allowed where the plain 'for' loop allows it
package test_unroll_soa_errors

V :: struct {
	x: f32,
}

make_array :: proc() -> (a: #soa[4]V) {
	return
}

main :: proc() {
	a: #soa[4]V
	s: #soa[]V
	d: #soa[dynamic]V
	f: #soa[dynamic; 4]V
	#unroll for v in s { _ = v }                                 // needs a count
	#unroll for v in d { _ = v }                                 // needs a count
	#unroll for v in f { _ = v }                                 // needs a count
	#unroll(2) for &v in make_array() { _ = v }                  // a value's columns have no address
	#unroll(2) for v in d { v.x = 1 }                            // not by reference
	#unroll for &v, i in a { v.x = f32(i) }                      // fine
	#unroll(2) for &v, i, lane in d { v.x = f32(i + lane) }      // fine
	#unroll(2, tail=.Unrolled) for v in make_array() { _ = v.x } // fine
}
