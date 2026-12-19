#+feature using-stmt
package pack

import sdl "vendor:sdl3"

bar :: proc() {
	using sdl.Scancode
}
