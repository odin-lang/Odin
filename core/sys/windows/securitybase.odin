#+build windows
package sys_windows

foreign import OneCoreUAP "system:OneCoreUAP.lib"

@(default_calling_convention="system")
foreign OneCoreUAP {
	DeriveCapabilitySidsFromName :: proc(
		CapName: LPCWSTR,
		CapabilityGroupSids: ^[^]PSID,
		CapabilityGroupSidCount: ^DWORD,
		CapabilitySids: ^[^]PSID,
		CapabilitySidCount: ^DWORD,
	) -> BOOL ---
}
