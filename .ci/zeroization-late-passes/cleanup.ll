declare i32 @__gxx_personality_v0(...)
declare void @callee()
declare void @clean() nounwind
define void @cleanup(i32 %x) "zeroize-stack"="used" "zero-call-used-regs"="all" "zeroize-flags" personality ptr @__gxx_personality_v0 {
 %slot = alloca i32, align 4
 store volatile i32 %x, ptr %slot
 invoke void @callee() to label %ok unwind label %bad
ok:
 ret void
bad:
 %e = landingpad {ptr,i32} cleanup
 call void @clean()
 resume {ptr,i32} %e
}
