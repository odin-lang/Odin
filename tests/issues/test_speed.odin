/*
	The tests that need `-o:speed`, built as one package by `run.bat` and `run.sh`.
	The asm tests are `#+build amd64` and empty elsewhere.
*/
package tests_issues_speed

@(require) import "test_range_snapshot"
@(require) import "test_issue_6344"
@(require) import "test_issue_asm_pinned_clobbers"
@(require) import "test_issue_asm_named_register_clobbers"
@(require) import "test_issue_asm_call_clobbers"
@(require) import "test_issue_asm_written_inputs"
@(require) import "test_issue_loaded_pointer_alignment"
@(require) import "test_issue_max_simd_align"
