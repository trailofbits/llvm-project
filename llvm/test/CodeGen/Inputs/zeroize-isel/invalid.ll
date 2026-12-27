; CHECK: error: {{.*}}in function opaque {{.*}}inline assembly may leave without a compiler-visible exit
define void @opaque() "zeroize-flags" "zero-call-used-regs"="all-gpr" {
  call void asm sideeffect "nop", "~{memory}"() nounwind
  unreachable
}
