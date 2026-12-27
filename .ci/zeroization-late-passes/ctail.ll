declare void @out(i32)
define void @tail(i32 %secret, i32 %public) "zero-call-used-regs"="all" {
  tail call void @out(i32 %public)
  ret void
}
