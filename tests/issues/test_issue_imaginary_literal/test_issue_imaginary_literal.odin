// Tests that an imaginary literal with a malformed magnitude is rejected. The tokenizer reads these
// as one token, and the invalid magnitude used to become a zero imaginary part.
package test_issue_imaginary_literal

valid_i :: 1e5i
valid_j :: 1.5e-3j
valid_k :: .5k
valid_dot :: 2.i

empty_exponent      :: 1ei     // Error
empty_signed        :: 0e+i    // Error
dot_empty_exponent  :: 1.ei    // Error
two_exponents       :: 0e5e1i  // Error
dot_two_exponents   :: .5e5e1i // Error
empty_exponent_j    :: 1ej     // Error
dot_empty_signed_k  :: 12.e+k  // Error
