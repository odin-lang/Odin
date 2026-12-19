package test_internal

import "base:intrinsics"
import "core:testing"

@(private="file") Box :: struct($T: typeid) { element: T }
@(private="file") Either :: union($T: typeid) { T }
@(private="file") Pair :: struct($T: typeid, $U: typeid) { t: T, u: U }

@(private="file") Box_Node :: Box(^Node)
@(private="file") Either_Node :: Either(^Node)
@(private="file") Pair_Node :: Pair(^Node, int)
@(private="file") Nested_Node :: Box(Box(^Node))
@(private="file") Aliased_Node :: Decl_Order_Box_Alias(^Node)
@(private="file") Elem_Node :: intrinsics.type_elem_type([]^Node)
@(private="file") Return_Node :: intrinsics.type_proc_return_type(proc() -> ^Node, 0)
@(private="file") Node :: struct {
	box:     Box_Node,
	either:  Either_Node,
	pair:    Pair_Node,
	nested:  Nested_Node,
	aliased: Aliased_Node,
	elem:    Elem_Node,
	ret:     Return_Node,
	visit:   proc(b: Box_Node),
	again:   Box_Node_Again,
}
@(private="file") Box_Node_Again :: Box_Node
Decl_Order_Box_Alias :: Box

@(test)
types_declared_after_use :: proc(t: ^testing.T) {
	n: Node
	n.box.element = &n
	n.pair.u = 7
	n.nested.element.element = &n
	n.either = &n
	n.elem = &n
	n.again.element = &n

	testing.expect(t, n.box.element == &n)
	testing.expect_value(t, n.pair.u, 7)
	testing.expect(t, n.nested.element.element == &n)
	testing.expect(t, n.either.(^Node) == &n)
	testing.expect(t, n.elem == &n)
	testing.expect(t, n.again.element == &n)
	testing.expect_value(t, size_of(Aliased_Node), size_of(rawptr))
	testing.expect_value(t, size_of(Return_Node), size_of(rawptr))
}
