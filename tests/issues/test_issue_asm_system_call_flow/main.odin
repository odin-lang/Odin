package test_issue_asm_system_call_flow

// Checked with -target:linux_amd64, -target:linux_arm64 and -target:linux_riscv64.
// A system call returns to the instruction after it, so a template that makes one falls through
// and needs no `-> !`. It was treated as a jump out of the template.
// Each architecture's file has one template declared diverging that falls through after its system call.

main :: proc() {
}
