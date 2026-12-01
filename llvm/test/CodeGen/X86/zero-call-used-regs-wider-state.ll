; "all" selects the vector and mask registers that the function's own target
; features enable. A callee built with wider features can leave data in state
; the caller cannot name: the bits above XMM, registers 16-31, the mask
; registers and the AMX tiles. That state is not selected, so it is neither
; cleared nor diagnosed. LangRef documents the limit; this test pins it.

; RUN: llc < %s -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs | FileCheck %s
; RUN: llc < %s -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -o /dev/null 2>&1 | count 0

declare void @callee(ptr)

; A legacy SSE clear leaves every bit above XMM unchanged.
define void @sse_only(ptr %p) "zero-call-used-regs"="all" "target-features"="+sse2,-avx" {
; CHECK-LABEL: sse_only:
; CHECK:          callq callee
; CHECK-NOT:      {{[yz]mm|%k[0-7]|vzero}}
; CHECK-COUNT-16: {{^[[:space:]]+}}xorps %xmm{{[0-9]+}}, %xmm{{[0-9]+}}
; CHECK-NOT:      {{[yz]mm|%k[0-7]|vzero|xmm(1[6-9]|2[0-9]|3[01])}}
; CHECK:          retq
  call void @callee(ptr %p)
  ret void
}

; A VEX clear zeroes registers 0-15 to their full width. Registers 16-31 and
; the mask registers have only EVEX encodings.
define void @avx_only(ptr %p) "zero-call-used-regs"="all" "target-features"="+avx,-avx512f" {
; CHECK-LABEL: avx_only:
; CHECK:          callq callee
; CHECK-NOT:      {{zmm|%k[0-7]}}
; CHECK-COUNT-16: vxorps %xmm{{[0-9]+}}, %xmm{{[0-9]+}}, %xmm{{[0-9]+}}
; CHECK-NOT:      {{zmm|%k[0-7]|[xy]mm(1[6-9]|2[0-9]|3[01])}}
; CHECK:          retq
  call void @callee(ptr %p)
  ret void
}

; With AVX-512F every vector and mask register is selected.
define void @avx512(ptr %p) "zero-call-used-regs"="all" "target-features"="+avx512f" {
; CHECK-LABEL: avx512:
; CHECK:          callq callee
; CHECK-COUNT-16: vxorps %xmm{{[0-9]+}}, %xmm{{[0-9]+}}, %xmm{{[0-9]+}}
; CHECK-COUNT-16: vpxord %zmm{{(1[6-9]|2[0-9]|3[01])}}, %zmm{{[0-9]+}}, %zmm{{[0-9]+}}
; CHECK-COUNT-8:  kxorw %k0, %k0, %k{{[0-7]}}
; CHECK:          retq
  call void @callee(ptr %p)
  ret void
}

; Tiles are never selected. A function that does not use AMX itself emits no
; TILERELEASE, so tile data written by the callee survives the return.
define void @amx_enabled(ptr %p) "zero-call-used-regs"="all" "target-features"="+amx-tile" {
; CHECK-LABEL: amx_enabled:
; CHECK:     callq callee
; CHECK-NOT: tile
; CHECK:     retq
  call void @callee(ptr %p)
  ret void
}
