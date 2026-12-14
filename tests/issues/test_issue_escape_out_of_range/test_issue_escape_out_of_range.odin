// Tests that a `\U` escape above U+10FFFF is rejected even when its top bit is set:
// `\UFFFFFFFF` used to overflow to a negative value and pass the range check.
package test_issue_escape_out_of_range

max_string :: "\U0010FFFF"
max_rune   :: '\U0010FFFF'

above_max_string   :: "\U00110000" // Error
top_bit_string     :: "\U80000000" // Error
all_bits_string    :: "\UFFFFFFFF" // Error
all_bits_rune      :: '\UFFFFFFFF' // Error
