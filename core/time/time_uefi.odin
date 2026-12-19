#+private
package time

import "base:intrinsics"
import "core:sys/uefi"

_IS_SUPPORTED :: true

_now :: proc "contextless" () -> Time {
	t: uefi.EFI_TIME
	if uefi.is_error(uefi.runtime_services.GetTime(&t, nil)) {
		return {}
	}
	r, ok := components_to_time(t.Year, t.Month, t.Day, t.Hour, t.Minute, t.Second, t.Nanosecond)
	if !ok {
		return {}
	}
	if t.TimeZone != uefi.EFI_UNSPECIFIED_TIMEZONE {
		r._nsec += i64(t.TimeZone) * i64(Minute)
	}
	return r
}

_sleep :: proc "contextless" (d: Duration) {
	if d > 0 {
		uefi.boot_services.Stall(uint(d / Microsecond))
	}
}

@(private="file") tick_frequency: u64
@(private="file") tick_timestamp: ^uefi.EFI_TIMESTAMP_PROTOCOL

@(private="file")
TSC_CALIBRATION :: 50 * Millisecond

@(private="file")
tick_init :: proc "contextless" () {
	guid := uefi.EFI_TIMESTAMP_PROTOCOL_GUID
	protocol: rawptr
	if !uefi.is_error(uefi.boot_services.LocateProtocol(&guid, nil, &protocol)) {
		timestamp := (^uefi.EFI_TIMESTAMP_PROTOCOL)(protocol)
		properties: uefi.EFI_TIMESTAMP_PROPERTIES
		if !uefi.is_error(timestamp.GetProperties(&properties)) && properties.Frequency != 0 && properties.EndValue == max(u64) {
			tick_timestamp = timestamp
			tick_frequency = properties.Frequency
			return
		}
	}
	when ODIN_ARCH == .amd64 {
		start := intrinsics.read_cycle_counter()
		_sleep(TSC_CALIBRATION)
		end := intrinsics.read_cycle_counter()
		tick_frequency = max(u64(end - start) * u64(Second / TSC_CALIBRATION), 1)
	} else {
		#panic("core:time: no tick source for this architecture on UEFI")
	}
}

_tick_now :: proc "contextless" () -> Tick {
	mul_div_u64 :: proc "contextless" (val, num, den: i64) -> i64 {
		q := val / den
		r := val % den
		return q * num + r * num / den
	}

	if tick_frequency == 0 {
		tick_init()
	}
	count: u64
	if tick_timestamp != nil {
		count = tick_timestamp.GetTimestamp()
	} else {
		count = u64(intrinsics.read_cycle_counter())
	}
	return Tick{_nsec = mul_div_u64(i64(count), 1e9, i64(tick_frequency))}
}

_yield :: proc "contextless" () {
}

_get_tsc_frequency :: proc "contextless" () -> (u64, bool) {
	if tick_frequency == 0 {
		tick_init()
	}
	return tick_frequency, tick_timestamp == nil
}
