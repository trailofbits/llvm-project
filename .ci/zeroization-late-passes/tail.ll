declare tailcc void @out(i32)
define tailcc void @tail(i32 %secret, i32 %public) "zero-call-used-regs"="all" {
  tail call tailcc void @out(i32 %public)
  ret void
}
