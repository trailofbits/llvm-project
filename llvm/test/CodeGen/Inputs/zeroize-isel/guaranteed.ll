; CHECK: error: {{.*}}in function protected {{.*}}"zeroize-flags" is not supported
declare tailcc void @callee()

define tailcc void @protected() "zeroize-flags" "zero-call-used-regs"="all-gpr" {
  tail call tailcc void @callee()
  ret void
}
