// Copyright 2026 The Go Authors. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

package exec

import (
	"internal/syscall/windows"
	"os"
	"sync"
	"syscall"
)

// legacyProcessInheritance reports whether process creation cannot restrict
// the handle set inherited by a child.
var legacyProcessInheritance = sync.OnceValue(func() bool {
	major, _, _ := windows.KernelVersion()
	return major < 6
})

// parentPipeCloseOnExec keeps the parent's end of a pipe out of the child on
// Windows versions without PROC_THREAD_ATTRIBUTE_HANDLE_LIST. XP inherits
// every inheritable handle when bInheritHandles is true. If the child inherits
// the parent's pipe end as well as its own, the pipe never reports EOF.
func parentPipeCloseOnExec(f *os.File) {
	if legacyProcessInheritance() {
		syscall.CloseOnExec(syscall.Handle(f.Fd()))
	}
}
