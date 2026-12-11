; RUN: opt -passes='sroa,mem2reg,dse' -verify-each -S %s | FileCheck %s

; SROA can discard an exemption, but splitting unmarked storage must not
; create one. Exercise both cases alongside a promotable alloca.

declare void @observe(ptr)

; CHECK-LABEL: define i32 @split(
; CHECK-DAG: [[FIRST:%.*]] = alloca i32, align {{[0-9]+}}{{$}}
; CHECK-DAG: [[SECOND:%.*]] = alloca i16, align {{[0-9]+}}{{$}}
; CHECK-DAG: [[SCRATCH:%.*]] = alloca i8, align 1, !nozeroize ![[EMPTY:[0-9]+]]
; CHECK-NOT: alloca
; CHECK: store volatile i32 %value, ptr [[FIRST]]
; CHECK: store volatile i16 7, ptr [[SECOND]]
; CHECK: call void @observe(ptr [[SCRATCH]])
; CHECK: ret i32 11
; CHECK: attributes #0 = { "zeroize-stack"="sensitive" }
; CHECK: ![[EMPTY]] = !{}
define i32 @split(i32 %value) "zeroize-stack"="sensitive" {
  %secret = alloca { i32, i16 }, align 4
  %scratch = alloca i8, align 1, !nozeroize !0
  %promotable = alloca i32, align 4, !nozeroize !0
  %second = getelementptr inbounds { i32, i16 }, ptr %secret, i32 0, i32 1
  store volatile i32 %value, ptr %secret, align 4
  store volatile i16 7, ptr %second, align 4
  store i8 0, ptr %scratch, align 1
  call void @observe(ptr %scratch)
  store i32 11, ptr %promotable, align 4
  %result = load i32, ptr %promotable, align 4
  ret i32 %result
}

!0 = !{}
