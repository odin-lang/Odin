package test_core_sys_info

import "core:log"
import "core:testing"
import si "core:sys/info"

@(test)
report :: proc(t: ^testing.T) {
	if version, ok := si.os_version(context.allocator); ok {
		defer si.destroy_os_version(version, context.allocator)
		log.infof("OS:        %v", version.full)
		log.infof("OS ver:    %v (kernel %v)", version.os, version.kernel)
	} else {
		log.info("OS:        unavailable")
	}
	log.infof("CPU:       %q", si.cpu_name())
	log.infof("Features:  %v", si.cpu_features())
	if physical, logical, ok := si.cpu_core_count(); ok {
		log.infof("Cores:     %vc/%vt", physical, logical)
	} else {
		log.info("Cores:     unavailable")
	}
	if total_ram, free_ram, total_swap, free_swap, ok := si.ram_stats(); ok {
		log.infof("RAM:       %#.1M free of %#.1M", free_ram, total_ram)
		log.infof("Swap:      %#.1M free of %#.1M", free_swap, total_swap)
	} else {
		log.info("RAM:       unavailable")
	}
	it: si.GPU_Iterator
	for gpu, i in si.iterate_gpus(&it) {
		log.infof("GPU %v:     %v %v, %#.1M", i, gpu.vendor, gpu.model, gpu.vram)
	}
}
