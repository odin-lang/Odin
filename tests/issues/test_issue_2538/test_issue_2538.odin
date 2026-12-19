// Also covers #2635, #3380 and #3588.
#+feature using-stmt
package test_issue_2538

import "core:testing"

Bar :: struct { a: f32 }
Foo :: struct { using bar: ^Bar, b: i32 }

assign_param :: proc(using foo: Foo) {
	a = 123
}

assign_stmt :: proc(foo: Foo) {
	using foo
	a += 1
}

@(test)
test_assign_through_using_pointer :: proc(t: ^testing.T) {
	target: Bar
	foo := Foo{bar = &target}
	assign_param(foo)
	testing.expect_value(t, target.a, 123)
	assign_stmt(foo)
	testing.expect_value(t, target.a, 124)
	for f in ([]Foo{foo}) {
		using f
		a += 1
	}
	testing.expect_value(t, target.a, 125)
	using g := Foo{bar = &target}
	a += 1
	testing.expect_value(t, target.a, 126)
}

static_through_nested :: proc() -> int {
	@(static) state: struct { foo: int }
	nested :: proc() {
		using state
		foo += 2
	}
	nested()
	nested()
	return state.foo
}

@(test)
test_using_static_in_nested_proc :: proc(t: ^testing.T) {
	testing.expect_value(t, static_through_nested(), 4)
}

Node :: struct { using next: ^Node, v: int }

Cycle_A :: struct { using b: ^Cycle_B, x: int }
Cycle_B :: struct { using a: ^Cycle_A, using d: Cycle_D, y: int }
Cycle_D :: struct { w: int }

Cycle_Root :: struct { #subtype first: Cycle_Back, using rest: Cycle_Leaf }
Cycle_Back :: struct { using up: ^Cycle_Root }
Cycle_Leaf :: struct { leaf: int }

CYCLE_ROOT :: Cycle_Root{rest = {leaf = 7}}

take_leaf :: proc(l: Cycle_Leaf) -> int { return l.leaf }

take_d :: proc(d: Cycle_D) -> int { return d.w }
take_d_ptr :: proc(d: ^Cycle_D) -> int { return d.w }

sum_two :: proc(using n: Node) -> int {
	return v + (next == nil ? 0 : next.v)
}

@(test)
test_cyclic_using :: proc(t: ^testing.T) {
	tail := Node{v = 2}
	head := Node{next = &tail, v = 1}
	testing.expect_value(t, sum_two(head), 3)

	a: Cycle_A
	b := Cycle_B{a = &a, d = {w = 5}, y = 20}
	a.b = &b
	a.x = 1
	testing.expect_value(t, a.y, 20)
	testing.expect_value(t, b.x, 1)
	testing.expect_value(t, a.w, 5)
	testing.expect_value(t, take_d(b), 5)
	testing.expect_value(t, take_d_ptr(&b), 5)
	testing.expect_value(t, take_d(a), 5)
	testing.expect_value(t, take_d_ptr(&a), 5)

	testing.expect_value(t, take_leaf(CYCLE_ROOT), 7)
	root := CYCLE_ROOT
	testing.expect_value(t, take_leaf(root), 7)
	testing.expect_value(t, root.leaf, 7)
}

Vector2 :: [2]f32

Entity :: struct {
	using position: Vector2,
	manager:        ^Entity_Manager,
	slot_index:     int,
}

Human :: struct {
	using entity: Entity,
	active:       bool,
}

Entity_Manager :: struct {
	humans: [dynamic]Human,
	walls:  map[Vector2]bool,
}

move_human :: proc(using human: ^Human, delta: Vector2) -> bool {
	next_position := position + delta
	if manager.walls[next_position] {
		return false
	}
	position = next_position
	slot_index += 1
	return active
}

@(test)
test_using_struct_in_a_cycle :: proc(t: ^testing.T) {
	m: Entity_Manager
	defer delete(m.humans)
	defer delete(m.walls)
	m.walls[{0, 2}] = true
	append(&m.humans, Human{entity = {manager = &m}, active = true})
	testing.expect(t, move_human(&m.humans[0], {0, 1}))
	testing.expect(t, !move_human(&m.humans[0], {0, 1}))
	testing.expect_value(t, m.humans[0].position, Vector2{0, 1})
	testing.expect_value(t, m.humans[0].slot_index, 1)
}
