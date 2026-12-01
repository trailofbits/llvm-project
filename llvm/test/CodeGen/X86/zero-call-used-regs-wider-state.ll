; "all" selects the vector and mask registers that the function's own target
; features enable. A callee built with wider features can leave data in state
; the caller cannot name: the bits above XMM, registers 16-31, the mask
; registers and the AMX tiles. That state is not selected, so it is neither
; cleared nor diagnosed. LangRef documents the limit; this test pins it.

; RUN: llc < %s -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -o %t
; RUN: FileCheck %s < %t
; RUN: FileCheck %s --check-prefix=LIMIT < %t
; RUN: llc < %s -mtriple=x86_64-unknown-linux-gnu -verify-machineinstrs -o /dev/null 2>&1 | count 0

declare void @callee(ptr)

; A legacy SSE clear leaves every bit above XMM unchanged.
define void @sse_only(ptr %p) "zero-call-used-regs"="all" "target-features"="+sse2,-avx" {
; CHECK-LABEL: sse_only:
; CHECK:          callq callee
; LIMIT-LABEL: sse_only:
; LIMIT:       callq callee
; LIMIT-NOT:   {{[yz]mm|%k[0-7]|vzero|xmm(1[6-9]|2[0-9]|3[01])}}
; LIMIT:       retq
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm0, %xmm0
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm1, %xmm1
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm2, %xmm2
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm3, %xmm3
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm4, %xmm4
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm5, %xmm5
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm6, %xmm6
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm7, %xmm7
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm8, %xmm8
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm9, %xmm9
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm10, %xmm10
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm11, %xmm11
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm12, %xmm12
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm13, %xmm13
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm14, %xmm14
; CHECK-DAG: {{^[[:space:]]+}}xorps %xmm15, %xmm15
; CHECK:          retq
  call void @callee(ptr %p)
  ret void
}

; A VEX clear zeroes registers 0-15 to their full width. Clearing registers
; 16-31 and the masks requires AVX-512F in these tests.
define void @avx_only(ptr %p) "zero-call-used-regs"="all" "target-features"="+avx,-avx512f" {
; CHECK-LABEL: avx_only:
; CHECK:          callq callee
; LIMIT-LABEL: avx_only:
; LIMIT:       callq callee
; LIMIT-NOT:   {{zmm|%k[0-7]|[xy]mm(1[6-9]|2[0-9]|3[01])}}
; LIMIT:       retq
; CHECK-DAG: vxorps %xmm0, %xmm0, %xmm0
; CHECK-DAG: vxorps %xmm1, %xmm1, %xmm1
; CHECK-DAG: vxorps %xmm2, %xmm2, %xmm2
; CHECK-DAG: vxorps %xmm3, %xmm3, %xmm3
; CHECK-DAG: vxorps %xmm4, %xmm4, %xmm4
; CHECK-DAG: vxorps %xmm5, %xmm5, %xmm5
; CHECK-DAG: vxorps %xmm6, %xmm6, %xmm6
; CHECK-DAG: vxorps %xmm7, %xmm7, %xmm7
; CHECK-DAG: vxorps %xmm8, %xmm8, %xmm8
; CHECK-DAG: vxorps %xmm9, %xmm9, %xmm9
; CHECK-DAG: vxorps %xmm10, %xmm10, %xmm10
; CHECK-DAG: vxorps %xmm11, %xmm11, %xmm11
; CHECK-DAG: vxorps %xmm12, %xmm12, %xmm12
; CHECK-DAG: vxorps %xmm13, %xmm13, %xmm13
; CHECK-DAG: vxorps %xmm14, %xmm14, %xmm14
; CHECK-DAG: vxorps %xmm15, %xmm15, %xmm15
; CHECK:          retq
  call void @callee(ptr %p)
  ret void
}

; With AVX-512F every vector and mask register is selected.
define void @avx512(ptr %p) "zero-call-used-regs"="all" "target-features"="+avx512f" {
; CHECK-LABEL: avx512:
; CHECK:          callq callee
; CHECK-DAG: vxorps %xmm0, %xmm0, %xmm0
; CHECK-DAG: vxorps %xmm1, %xmm1, %xmm1
; CHECK-DAG: vxorps %xmm2, %xmm2, %xmm2
; CHECK-DAG: vxorps %xmm3, %xmm3, %xmm3
; CHECK-DAG: vxorps %xmm4, %xmm4, %xmm4
; CHECK-DAG: vxorps %xmm5, %xmm5, %xmm5
; CHECK-DAG: vxorps %xmm6, %xmm6, %xmm6
; CHECK-DAG: vxorps %xmm7, %xmm7, %xmm7
; CHECK-DAG: vxorps %xmm8, %xmm8, %xmm8
; CHECK-DAG: vxorps %xmm9, %xmm9, %xmm9
; CHECK-DAG: vxorps %xmm10, %xmm10, %xmm10
; CHECK-DAG: vxorps %xmm11, %xmm11, %xmm11
; CHECK-DAG: vxorps %xmm12, %xmm12, %xmm12
; CHECK-DAG: vxorps %xmm13, %xmm13, %xmm13
; CHECK-DAG: vxorps %xmm14, %xmm14, %xmm14
; CHECK-DAG: vxorps %xmm15, %xmm15, %xmm15
; CHECK-DAG: vpxord %zmm16, %zmm16, %zmm16
; CHECK-DAG: vpxord %zmm17, %zmm17, %zmm17
; CHECK-DAG: vpxord %zmm18, %zmm18, %zmm18
; CHECK-DAG: vpxord %zmm19, %zmm19, %zmm19
; CHECK-DAG: vpxord %zmm20, %zmm20, %zmm20
; CHECK-DAG: vpxord %zmm21, %zmm21, %zmm21
; CHECK-DAG: vpxord %zmm22, %zmm22, %zmm22
; CHECK-DAG: vpxord %zmm23, %zmm23, %zmm23
; CHECK-DAG: vpxord %zmm24, %zmm24, %zmm24
; CHECK-DAG: vpxord %zmm25, %zmm25, %zmm25
; CHECK-DAG: vpxord %zmm26, %zmm26, %zmm26
; CHECK-DAG: vpxord %zmm27, %zmm27, %zmm27
; CHECK-DAG: vpxord %zmm28, %zmm28, %zmm28
; CHECK-DAG: vpxord %zmm29, %zmm29, %zmm29
; CHECK-DAG: vpxord %zmm30, %zmm30, %zmm30
; CHECK-DAG: vpxord %zmm31, %zmm31, %zmm31
; CHECK-DAG: kxorw %k0, %k0, %k0
; CHECK-DAG: kxorw %k0, %k0, %k1
; CHECK-DAG: kxorw %k0, %k0, %k2
; CHECK-DAG: kxorw %k0, %k0, %k3
; CHECK-DAG: kxorw %k0, %k0, %k4
; CHECK-DAG: kxorw %k0, %k0, %k5
; CHECK-DAG: kxorw %k0, %k0, %k6
; CHECK-DAG: kxorw %k0, %k0, %k7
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
