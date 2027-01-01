// Tests issue #8577 https://github.com/odin-lang/Odin/issues/8577
// An #soa type whose element refers back to it made `-debug` builds recurse until the compiler crashed
package test_issue_8577

import "core:testing"

Dynamic_Node :: struct {
	next:  #soa^#soa[dynamic]Dynamic_Node,
	value: int,
}

Slice_Node :: struct {
	children: #soa[]Slice_Node,
	value:    int,
}

Fixed_Node :: struct {
	group: ^#soa[4]Fixed_Node,
	value: int,
}

@(test)
test_soa_dynamic_self_reference :: proc(t: ^testing.T) {
	nodes: #soa[dynamic]Dynamic_Node
	defer delete(nodes)
	append_soa(&nodes, Dynamic_Node{value = 10}, Dynamic_Node{value = 20})
	nodes[0].next = &nodes[1]

	testing.expect_value(t, nodes[0].next.value, 20)
	nodes[0].next.value = 25
	testing.expect_value(t, nodes.value[1], 25)
}

@(test)
test_soa_slice_self_reference :: proc(t: ^testing.T) {
	leaves: #soa[2]Slice_Node
	leaves.value = {3, 4}
	root := Slice_Node{children = leaves[:], value = 1}

	testing.expect_value(t, len(root.children), 2)
	testing.expect_value(t, root.children[1].value, 4)
}

@(test)
test_soa_fixed_self_reference :: proc(t: ^testing.T) {
	group: #soa[4]Fixed_Node
	for i in 0..<4 {
		group[i] = Fixed_Node{group = &group, value = i*i}
	}

	testing.expect_value(t, group[2].group[3].value, 9)
}
