; RUN: opt -passes=hotcoldsplit -hotcoldsplit-threshold=0 -verify-each -S %s | FileCheck %s

; The extracted code executes in its own function. Its protection cannot be
; provided by the original function's epilogue after the helper returns.

; CHECK-LABEL: define void @protected_body(
; CHECK-SAME: #[[BODY:[0-9]+]]
; CHECK: call void @protected_body.cold.1(
; CHECK-LABEL: define internal void @protected_body.cold.1(
; CHECK-SAME: #[[HELPER:[0-9]+]]
; CHECK: store volatile i32 %value, ptr %output
; CHECK: call void @cold_sink()
; CHECK: attributes #[[BODY]] = {
; CHECK-SAME: "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
; CHECK: attributes #[[HELPER]] = {
; CHECK-SAME: "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
define void @protected_body(i1 %skip, i32 %value, ptr %output) #0 {
entry:
  br i1 %skip, label %done, label %cold

cold:
  store volatile i32 %value, ptr %output
  call void @cold_sink()
  br label %done

done:
  ret void
}

declare void @cold_sink() cold

attributes #0 = { "zero-call-used-regs"="all" "zeroize-flags" "zeroize-stack"="used" }
