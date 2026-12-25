package test_core_container

import "base:runtime"
import "core:container/lru"
import "core:strings"
import "core:testing"

@(test)
test_lru_overwrite_calls_on_remove_and_replaces_key :: proc(t: ^testing.T) {
	Removed :: struct {
		count:      int,
		last_value: int,
		alloc:      runtime.Allocator,
	}

	rem := Removed{alloc = context.allocator}

	c: lru.Cache(string, int)
	lru.init(&c, 2)
	defer lru.destroy(&c, true)

	c.on_remove_user_data = &rem
	c.on_remove = proc(key: string, value: int, ud: rawptr) {
		r := (^Removed)(ud)
		r.count += 1
		r.last_value = value
		delete(key, r.alloc)
	}

	k1 := strings.clone("alpha")
	testing.expect_value(t, lru.set(&c, k1, 10), nil)
	k2 := strings.clone("beta")
	testing.expect_value(t, lru.set(&c, k2, 20), nil)
	testing.expect_value(t, c.count, 2)

	// Overwrite "alpha" with a distinct heap-cloned key; old key must be freed via on_remove
	// and the cache map/node must store the new key without dangling.
	k1_new := strings.clone("alpha")
	testing.expect_value(t, lru.set(&c, k1_new, 11), nil)
	testing.expect_value(t, c.count, 2)
	testing.expect_value(t, rem.count, 1)
	testing.expect_value(t, rem.last_value, 10)

	// "alpha" is now MRU and "beta" is LRU; inserting "gamma" must evict "beta".
	k3 := strings.clone("gamma")
	testing.expect_value(t, lru.set(&c, k3, 30), nil)
	testing.expect_value(t, c.count, 2)
	testing.expect_value(t, rem.count, 2)
	testing.expect_value(t, rem.last_value, 20)

	v, ok := lru.get(&c, "alpha")
	testing.expect(t, ok)
	testing.expect_value(t, v, 11)
	testing.expect(t, !lru.exists(&c, "beta"))
}

@(test)
test_lru_oom_preserves_count_and_state :: proc(t: ^testing.T) {
	Failing_Allocator :: struct {
		fail: bool,
		backing: runtime.Allocator,
	}

	fa_proc :: proc(
		allocator_data: rawptr, mode: runtime.Allocator_Mode,
		size, alignment: int, old_memory: rawptr, old_size: int,
		location := #caller_location,
	) -> ([]byte, runtime.Allocator_Error) {
		fa := (^Failing_Allocator)(allocator_data)
		if fa.fail && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
			return nil, .Out_Of_Memory
		}
		return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, location)
	}

	node_fa := Failing_Allocator{backing = context.allocator}
	node_alloc := runtime.Allocator{procedure = fa_proc, data = &node_fa}

	entries_fa := Failing_Allocator{backing = context.allocator}
	entries_alloc := runtime.Allocator{procedure = fa_proc, data = &entries_fa}

	c: lru.Cache(int, int)
	lru.init(&c, 4, entries_alloc, node_alloc)
	defer lru.destroy(&c, false)

	testing.expect_value(t, lru.set(&c, 1, 100), nil)
	testing.expect_value(t, c.count, 1)

	// Node allocation OOM must not increment c.count.
	node_fa.fail = true
	testing.expect_value(t, lru.set(&c, 2, 200), runtime.Allocator_Error.Out_Of_Memory)
	testing.expect_value(t, c.count, 1)
	testing.expect(t, !lru.exists(&c, 2))
	node_fa.fail = false

	// Entries map allocation OOM must not increment c.count or leak a node.
	entries_fa.fail = true
	// Force map reserve beyond initial capacity if needed by setting with failing entries allocator
	// on a fresh cache.
	c2: lru.Cache(int, int)
	lru.init(&c2, 4, entries_alloc, node_alloc)
	defer lru.destroy(&c2, false)
	testing.expect_value(t, lru.set(&c2, 1, 100), runtime.Allocator_Error.Out_Of_Memory)
	testing.expect_value(t, c2.count, 0)
	entries_fa.fail = false

	// Subsequent normal inserts still work cleanly.
	testing.expect_value(t, lru.set(&c, 2, 200), nil)
	testing.expect_value(t, c.count, 2)
	v, ok := lru.get(&c, 2)
	testing.expect(t, ok)
	testing.expect_value(t, v, 200)
}
