package fixture_downloader

import "core:crypto/hash"
import "core:crypto/tls"
import "core:net"
import "core:time"

Fixture_Set :: struct {
	name:      string,
	repo:      string,
	commit:    string,
	directory: string,
}

SETS :: []Fixture_Set{
	{
		name      = "tests",
		repo      = "odin-lang/test-assets",
		commit    = "a4204e30970455d1f4c07f5271ad94055950af12",
		directory = "tests/core/assets",
	},
}

Options :: struct {
	set:    string `args:"pos=0,required"`,
	update: bool,
	debug:  bool,
}

USAGE :: `usage:
  fixture-downloader <set>          downloads the fixtures of <set> that are missing or changed,
                                    and verifies them against its manifests
  fixture-downloader <set> -debug   the same, listing each file it writes
  fixture-downloader <set> -update  compares the fixtures on disk against the manifests and lists
                                    the manifest lines to use, downloading nothing
  fixture-downloader -help          shows the usage

sets:
  tests:	Verifies and optionally downloads https://github.com/odin-lang/test-assets into tests/core/assets.

The fixtures go below ODIN_ROOT, or below the output of "odin root" if ODIN_ROOT isn't set.
`

HOST             :: "raw.githubusercontent.com"
HMAC_KEY         :: "https://odin-lang.org"
HMAC_ALGORITHM   :: hash.Algorithm.SHA3_512
DIGEST_SIZE      :: 64
REQUEST_OVERHEAD :: 64 * 1024
RECEIVE_TIMEOUT  :: 30 * time.Second
SIZE_HEADER      :: "# Size"

Entry :: struct {
	name:   string,
	size:   int,
	digest: string,
}

Suite :: struct {
	name:        string,
	label:       string,
	manifest:    string,
	path:        string,
	files:       [dynamic]Entry,
	archive:     Entry,
	has_archive: bool,
}

Local_State :: enum {
	Ok,
	Missing,
	Changed,
}

Download_Error :: union #shared_nil {
	net.Network_Error,
	tls.Error,
}

Head :: struct {
	size:           int,
	status:         int,
	content_length: int,
	chunked:        bool,
}
