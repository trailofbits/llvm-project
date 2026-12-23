; Both FP results start in the low lane of an incoming vector. The integer
; truncations can likewise lower without a write at the result width.
define double @first(<2 x double> %x) #0 {
  %r = extractelement <2 x double> %x, i32 0
  ret double %r
}

define float @single(<4 x float> %x) #0 {
  %r = extractelement <4 x float> %x, i32 0
  ret float %r
}

define i32 @low32(i64 %x) #0 {
  %r = trunc i64 %x to i32
  ret i32 %r
}

define i16 @low16(i64 %x) #0 {
  %r = trunc i64 %x to i16
  ret i16 %r
}

define i8 @low8(i64 %x) #0 {
  %r = trunc i64 %x to i8
  ret i8 %r
}

define i1 @low1(i64 %x) #0 {
  %r = trunc i64 %x to i1
  ret i1 %r
}

define i17 @low17(i64 %x) #0 {
  %r = trunc i64 %x to i17
  ret i17 %r
}

define i48 @low48(i64 %x) #0 {
  %r = trunc i64 %x to i48
  ret i48 %r
}

define signext i16 @signed16(i64 %x) #0 {
  %r = trunc i64 %x to i16
  ret i16 %r
}

define zeroext i8 @unsigned8(i64 %x) #0 {
  %r = trunc i64 %x to i8
  ret i8 %r
}

define float @undefined() #0 {
  ret float undef
}

define i64 @full(i64 %x) #0 {
  ret i64 %x
}

define double @registers_only(double %x) "zero-call-used-regs"="all" {
  ret double %x
}

attributes #0 = { "zero-call-used-regs"="all" "zeroize-stack"="used" "zeroize-flags" }
