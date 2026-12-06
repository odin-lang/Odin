package test_issue_2135

import "base:intrinsics"
import "base:runtime"
import objc "core:sys/darwin/ObjectiveC"

called: int

on_test :: proc "c" (self: objc.id, cmd: objc.SEL) {
	called += 1
}

main :: proc() {
	super_class := objc.objc_lookUpClass("NSObject")
	cls := objc.objc_allocateClassPair(super_class, "Issue2135Object", 0)
	test_sel := intrinsics.objc_find_selector("issue2135Test")
	objc.class_addMethod(cls, test_sel, auto_cast on_test, "v@:")
	objc.objc_registerClassPair(cls)

	obj := intrinsics.objc_send(objc.id, cls, "alloc")
	obj = intrinsics.objc_send(objc.id, obj, "init")
	responds := intrinsics.objc_send(bool, obj, "respondsToSelector:", test_sel)
	intrinsics.objc_send(nil, obj, "issue2135Test")
	same_class := intrinsics.objc_send(objc.Class, obj, "class") == cls
	intrinsics.objc_send(nil, obj, "release")

	if !responds || !same_class || called != 1 {
		runtime.trap()
	}
}
