declare void @sink(i32) nounwind
define i32 @across(i32 %x) nounwind "zeroize-stack"="used" "zero-call-used-regs"="all" "zeroize-flags" {
  %p = alloca [32 x i8], align 4
  store volatile i32 %x, ptr %p
  call void @sink(i32 %x)
  %y = load volatile i32, ptr %p
  %z = xor i32 %y, %x
  ret i32 %z
}
