define void @probe(i32 %x) nounwind "zeroize-stack"="used" "zero-call-used-regs"="all" "zeroize-flags" {
  %p = alloca [512 x i8], align 4
  store volatile i32 %x, ptr %p
  ret void
}
