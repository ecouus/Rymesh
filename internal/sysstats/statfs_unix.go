//go:build darwin || linux

package sysstats

import "syscall"

// statfs answers as df does: used excludes the blocks kept for root, and the
// percentage is used / (used + available to users).
func statfs(path string) (total, used, avail uint64, ok bool) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		return 0, 0, 0, false
	}
	bs := uint64(st.Bsize)
	if st.Bfree > st.Blocks {
		st.Bfree = st.Blocks
	}
	return uint64(st.Blocks) * bs, (uint64(st.Blocks) - uint64(st.Bfree)) * bs, uint64(st.Bavail) * bs, true
}
