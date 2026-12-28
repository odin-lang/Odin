#+build linux, darwin, freebsd, openbsd, netbsd
package net
/*
	Package net implements cross-platform Berkeley Sockets, DNS resolution and associated procedures.
	For other protocols and their features, see subdirectories of this package.
*/

/*
	Copyright 2022 Tetralux        <tetraluxonpc@gmail.com>
	Copyright 2022 Colin Davidson  <colrdavidson@gmail.com>
	Copyright 2022 Jeroen van Rijn <nom@duclavier.com>.
	Copyright 2024 Feoramund       <rune@swevencraft.org>.
	Made available under Odin's license.

	List of contributors:
		Tetralux:        Initial implementation
		Colin Davidson:  Linux platform code, OSX platform code, Odin-native DNS resolver
		Jeroen van Rijn: Cross platform unification, code style, documentation
		Feoramund:       FreeBSD platform code
*/
import "core:os"
import "core:strings"
import "core:sync"

/*
	Replaces environment placeholders in `dns_configuration`.
	Is automatically called, once, by `get_dns_records_*`.
*/
@(private)
_init_dns_configuration :: proc() {
	sync.once_do(&dns_config_initialized, proc() {
		if os.exists(dns_configuration.resolv_conf) {
			return
		}

		// Termux has the environment variable PREFIX which points to the "root" directory to use.
		// Resolve "$PREFIX/etc/resolv.conf" and "$PREFIX/etc/hosts".

		prefix, prefix_err := os.lookup_env_buf(dns_configuration.resolv_conf_buf[:], "PREFIX")
		if prefix_err != nil {
			return
		}
		copy(dns_configuration.hosts_file_buf[:], dns_configuration.resolv_conf_buf[:])

		resolv_conf: {
			n := copy(dns_configuration.resolv_conf_buf[len(prefix):], dns_configuration.resolv_conf)
			if n != len(dns_configuration.resolv_conf) {
				dns_configuration.resolv_conf_buf = 0
				break resolv_conf
			}

			dns_configuration.resolv_conf = string(dns_configuration.resolv_conf_buf[:len(prefix)+n])
		}

		hosts_file: {
			n := copy(dns_configuration.hosts_file_buf[len(prefix):], dns_configuration.hosts_file)
			if n != len(dns_configuration.hosts_file) {
				dns_configuration.hosts_file_buf = 0
				break hosts_file
			}

			dns_configuration.hosts_file = string(dns_configuration.hosts_file_buf[:len(prefix)+n])
		}
	})
}

@(private)
_get_dns_records_os :: proc(hostname: string, type: DNS_Record_Type, allocator := context.allocator) -> (records: []DNS_Record, err: DNS_Error) {
	context.allocator = allocator

	if type != .SRV {
		ok := validate_hostname(hostname)
		if !ok {
			return nil, .Invalid_Hostname_Error
		}
	}

	// Android has no resolv.conf: its resolver is netd.
	when ODIN_PLATFORM_SUBTARGET != .Android {
		name_servers, resolve_ok := load_resolv_conf(dns_configuration.resolv_conf)
		defer delete(name_servers)
		if !resolve_ok {
			return nil, .Invalid_Resolv_Config_Error
		}
		if len(name_servers) == 0 {
			return
		}
	}

	hosts, hosts_ok := load_hosts(dns_configuration.hosts_file)
	if !hosts_ok {
		return nil, .Invalid_Hosts_Config_Error
	}
	defer {
		for h in hosts {
			delete(h.name)
		}
		delete(hosts)
	}

	host_overrides := make([dynamic]DNS_Record)
	clean_hostname := strings.trim_suffix(hostname, ".")
	for host in hosts {
		if !strings.equal_fold(strings.trim_suffix(host.name, "."), clean_hostname) {
			continue
		}

		if type == .IP4 && family_from_address(host.addr) == .IP4 {
			record := DNS_Record_IP4{
				base = {
					record_name = strings.clone(hostname),
					ttl_seconds = 0,
				},
				address = host.addr.(IP4_Address),
			}
			append(&host_overrides, record)
		} else if type == .IP6 && family_from_address(host.addr) == .IP6 {
			record := DNS_Record_IP6{
				base = {
					record_name = strings.clone(hostname),
					ttl_seconds = 0,
				},
				address = host.addr.(IP6_Address),
			}
			append(&host_overrides, record)
		}
	}

	if len(host_overrides) > 0 {
		return host_overrides[:], nil
	}

	when ODIN_PLATFORM_SUBTARGET == .Android {
		return get_dns_records_from_netd(hostname, type)
	} else {
		return get_dns_records_from_nameservers(hostname, type, name_servers, host_overrides[:])
	}
}
