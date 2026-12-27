; CHECK: error: {{.*}}in function protected {{.*}}stack or flags clearing does not support musttail
declare void @callee()

define void @protected() "zeroize-flags" "zero-call-used-regs"="all" {
  musttail call void @callee()
  ret void
}
