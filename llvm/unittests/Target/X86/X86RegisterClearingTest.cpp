//===- X86RegisterClearingTest.cpp
//-----------------------------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// The call-used register clearing on X86 clears every register it is asked
// for or reports the ones it cannot. These tests ask for the whole set the
// prologue/epilogue inserter can build on a range of subtargets and check that
// nothing is dropped in between.
//
//===----------------------------------------------------------------------===//

#include "X86InstrInfo.h"
#include "X86RegisterInfo.h"
#include "X86Subtarget.h"
#include "llvm/ADT/APInt.h"
#include "llvm/CodeGen/MachineFunction.h"
#include "llvm/CodeGen/MachineInstrBuilder.h"
#include "llvm/CodeGen/MachineModuleInfo.h"
#include "llvm/CodeGen/MachineRegisterInfo.h"
#include "llvm/CodeGen/TargetFrameLowering.h"
#include "llvm/IR/DiagnosticInfo.h"
#include "llvm/IR/DiagnosticPrinter.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/Module.h"
#include "llvm/MC/MCInst.h"
#include "llvm/MC/MCInstrAnalysis.h"
#include "llvm/MC/TargetRegistry.h"
#include "llvm/Support/TargetSelect.h"
#include "llvm/Target/TargetMachine.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include <cctype>

using namespace llvm;
using testing::HasSubstr;

namespace {
struct ClearingSubtarget {
  const char *Triple;
  const char *Features;
  /// Registers the subtarget can write but cannot clear, which the emitter
  /// must report. Null when every requested register is clearable.
  const char *Uncleared;
};

class X86RegisterClearingTest
    : public testing::TestWithParam<ClearingSubtarget> {
protected:
  LLVMContext Context;
  std::unique_ptr<TargetMachine> TM;
  std::unique_ptr<Module> Mod;
  std::unique_ptr<MachineModuleInfo> MMI;
  MachineFunction *MF = nullptr;
  const X86Subtarget *STI = nullptr;
  const X86RegisterInfo *TRI = nullptr;
  const X86InstrInfo *TII = nullptr;
  std::unique_ptr<MCInstrAnalysis> MIA;
  std::string Diagnostics;
  unsigned Errors = 0;

  static void SetUpTestSuite() {
    LLVMInitializeX86TargetInfo();
    LLVMInitializeX86Target();
    LLVMInitializeX86TargetMC();
  }

  void SetUp() override {
    Triple TT(GetParam().Triple);
    std::string Error;
    const Target *T = TargetRegistry::lookupTarget(TT, Error);
    ASSERT_NE(T, nullptr) << Error;
    TM.reset(T->createTargetMachine(TT, "", GetParam().Features,
                                    TargetOptions(), std::nullopt));
    ASSERT_NE(TM, nullptr);
    Mod = std::make_unique<Module>("clearing", Context);
    Mod->setDataLayout(TM->createDataLayout());
    auto *F =
        Function::Create(FunctionType::get(Type::getVoidTy(Context), false),
                         GlobalValue::ExternalLinkage, "test", *Mod);
    ReturnInst::Create(Context, BasicBlock::Create(Context, "entry", F));
    F->addFnAttr("zero-call-used-regs", "all");
    MMI = std::make_unique<MachineModuleInfo>(TM.get());
    MF = &MMI->getOrCreateMachineFunction(*F);
    MF->getProperties().set(MachineFunctionProperties::Property::NoVRegs);
    MF->getRegInfo().freezeReservedRegs();
    STI = &MF->getSubtarget<X86Subtarget>();
    TRI = STI->getRegisterInfo();
    TII = STI->getInstrInfo();
    MIA.reset(T->createMCInstrAnalysis(TII));
    ASSERT_NE(MIA, nullptr);
    Context.setDiagnosticHandlerCallBack(
        [](const DiagnosticInfo *DI, void *Opaque) {
          auto &Self = *static_cast<X86RegisterClearingTest *>(Opaque);
          raw_string_ostream OS(Self.Diagnostics);
          DiagnosticPrinterRawOStream Printer(OS);
          DI->print(Printer);
          Self.Errors += DI->getSeverity() == DS_Error;
        },
        this);
  }

  /// A block that leaves through \p ExitOpcode, a return unless told otherwise.
  MachineBasicBlock &addExit(unsigned ExitOpcode = 0) {
    auto *MBB = MF->CreateMachineBasicBlock();
    MF->push_back(MBB);
    if (ExitOpcode == 0) {
      ExitOpcode = STI->is64Bit() ? X86::RET64 : X86::RET32;
      BuildMI(*MBB, MBB->end(), DebugLoc(), TII->get(ExitOpcode)).addImm(0);
    } else {
      BuildMI(*MBB, MBB->end(), DebugLoc(), TII->get(ExitOpcode));
    }
    return *MBB;
  }

  /// The widest set the prologue/epilogue inserter builds: every allocatable
  /// register that is not fixed, callee-saved, or the return address.
  BitVector requestedSet() {
    BitVector Set = TRI->getAllocatableSet(*MF);
    for (MCRegister Reg : Set.set_bits())
      if (TRI->isFixedRegister(*MF, Reg))
        Set.reset(Reg);
    for (const MCPhysReg *CSRegs = TRI->getCalleeSavedRegs(MF);
         MCPhysReg CSReg = *CSRegs; ++CSRegs)
      for (MCRegister Reg : TRI->sub_and_superregs_inclusive(CSReg))
        Set.reset(Reg.id());
    if (MCRegister RAReg = TRI->getRARegister())
      for (MCRegister Reg : TRI->sub_and_superregs_inclusive(RAReg))
        Set.reset(Reg.id());
    return Set;
  }

  BitVector regs(std::initializer_list<MCRegister> Registers) {
    BitVector Result(TRI->getNumRegs());
    for (MCRegister Reg : Registers)
      Result.set(Reg);
    return Result;
  }

  /// Emit the clear at the exit: in front of the terminator, or in front of
  /// the last instruction when the exit is not one, as the coordinator does
  /// for an exit that leaves through a call.
  void clear(MachineBasicBlock &MBB, const BitVector &Set) {
    const TargetFrameLowering &TFI = *STI->getFrameLowering();
    MachineBasicBlock::iterator Exit = MBB.getFirstTerminator();
    if (Exit == MBB.end())
      Exit = std::prev(MBB.end());
    TFI.emitZeroCallUsedRegs(Set, MBB, Exit, nullptr);
  }

  unsigned count(const MachineBasicBlock &MBB, unsigned Opcode) {
    return llvm::count_if(
        MBB, [&](const MachineInstr &MI) { return MI.getOpcode() == Opcode; });
  }

  bool clearsSuperRegister(const MachineInstr &MI, MCRegister Reg) {
    const MCInstrDesc &Desc = MI.getDesc();
    unsigned NumDefs = Desc.getNumDefs();
    if (NumDefs == 0)
      return false;
    MCInst Inst;
    Inst.setOpcode(MI.getOpcode());
    for (unsigned I = 0; I != NumDefs; ++I)
      Inst.addOperand(MCOperand::createReg(MI.getOperand(I).getReg()));
    APInt Mask(NumDefs + Desc.implicit_defs().size(), 0);
    MIA->clearsSuperRegisters(*TRI, Inst, Mask);
    for (unsigned I = 0; I != NumDefs; ++I)
      if (Mask[I] && TRI->isSuperRegister(MI.getOperand(I).getReg(), Reg))
        return true;
    return false;
  }

  /// Whether the emitted clears write all of \p Reg, including architectural
  /// zero extension. The x87 fill has no register operands and is checked by
  /// count. An overlapping partial write does not discharge a wider request.
  bool cleared(MachineBasicBlock &MBB, MCRegister Reg) {
    for (MachineInstr &MI : MBB) {
      if (MI.isTerminator() || MI.getOpcode() == X86::MMX_EMMS)
        continue;
      // V_SET0 expands to legacy SSE or VEX according to the subtarget. Only
      // the latter clears the upper lanes; inspect the actual encoding.
      if (MI.getOpcode() == X86::V_SET0 ||
          MI.getOpcode() == X86::AVX512_128_SET0)
        TII->expandPostRAPseudo(MI);
      if (MI.definesRegister(Reg, TRI) || clearsSuperRegister(MI, Reg))
        return true;
    }
    return false;
  }

  /// Whether a diagnostic names \p Reg, as one entry of its quoted list.
  bool reported(MCRegister Reg) {
    std::string Name = TRI->getName(Reg);
    for (const char *Before : {"'", ", "})
      for (const char *After : {"'", ","})
        if (Diagnostics.find(Before + Name + After) != std::string::npos)
          return true;
    return false;
  }

  bool hasX87AndMMX() const {
    return STI->hasX87() && !STI->useSoftFloat() && STI->hasMMX();
  }
};

TEST_P(X86RegisterClearingTest, PartialWritesDoNotClearWholeRegisters) {
  auto &MBB = addExit();
  BuildMI(MBB, MBB.getFirstTerminator(), DebugLoc(), TII->get(X86::MOV8ri),
          X86::AL)
      .addImm(0);
  EXPECT_TRUE(cleared(MBB, X86::AL));
  EXPECT_FALSE(cleared(MBB, X86::AH));
  EXPECT_FALSE(cleared(MBB, X86::AX));
  EXPECT_FALSE(cleared(MBB, X86::EAX));
  if (STI->is64Bit())
    EXPECT_FALSE(cleared(MBB, X86::RAX));

  if (!STI->hasSSE1())
    return;
  BuildMI(MBB, MBB.getFirstTerminator(), DebugLoc(), TII->get(X86::XORPSrr),
          X86::XMM0)
      .addReg(X86::XMM0, RegState::Undef)
      .addReg(X86::XMM0, RegState::Undef);
  EXPECT_TRUE(cleared(MBB, X86::XMM0));
  EXPECT_FALSE(cleared(MBB, X86::YMM0));
  EXPECT_FALSE(cleared(MBB, X86::ZMM0));
}

TEST_P(X86RegisterClearingTest,
       ArchitecturalZeroExtensionCoversSuperRegisters) {
  auto &MBB = addExit();
  BuildMI(MBB, MBB.getFirstTerminator(), DebugLoc(), TII->get(X86::XOR32rr),
          X86::EAX)
      .addReg(X86::EAX, RegState::Undef)
      .addReg(X86::EAX, RegState::Undef);
  EXPECT_TRUE(cleared(MBB, X86::EAX));
  if (STI->is64Bit())
    EXPECT_TRUE(cleared(MBB, X86::RAX));

  if (!STI->hasSSE1())
    return;
  BuildMI(MBB, MBB.getFirstTerminator(), DebugLoc(), TII->get(X86::V_SET0),
          X86::XMM0);
  EXPECT_TRUE(cleared(MBB, X86::XMM0));
  EXPECT_EQ(cleared(MBB, X86::YMM0), STI->hasAVX());
  EXPECT_EQ(cleared(MBB, X86::ZMM0), STI->hasAVX());

  if (!STI->hasAVX512() || !STI->is64Bit())
    return;
  BuildMI(MBB, MBB.getFirstTerminator(), DebugLoc(),
          TII->get(X86::AVX512_128_SET0), X86::XMM16);
  EXPECT_TRUE(cleared(MBB, X86::XMM16));
  EXPECT_TRUE(cleared(MBB, X86::YMM16));
  EXPECT_TRUE(cleared(MBB, X86::ZMM16));
}

TEST_P(X86RegisterClearingTest, EveryRequestedRegisterClearedOrReported) {
  auto &MBB = addExit();
  BitVector Set = requestedSet();

  // These never reach the emitter, and it says so; keep that true.
  EXPECT_FALSE(Set.test(X86::TMM0));
  EXPECT_FALSE(Set.test(X86::K0_K1));
  EXPECT_FALSE(Set.test(X86::ST0));
  EXPECT_FALSE(Set.test(X86::FP7));

  clear(MBB, Set);

  const bool X87Filled = count(MBB, X86::LD_F0) == 8;
  EXPECT_EQ(count(MBB, X86::LD_F0), count(MBB, X86::ST_FPrr));
  for (MCRegister Reg : Set.set_bits()) {
    bool IsX87 =
        X86::RFP80RegClass.contains(Reg) || X86::VR64RegClass.contains(Reg);
    EXPECT_TRUE((IsX87 && X87Filled) || cleared(MBB, Reg) || reported(Reg))
        << "register " << TRI->getName(Reg) << " neither cleared nor reported";
  }

  if (const char *Uncleared = GetParam().Uncleared) {
    EXPECT_EQ(Errors, 1u) << Diagnostics;
    EXPECT_THAT(Diagnostics, HasSubstr(Uncleared));
    EXPECT_THAT(Diagnostics, HasSubstr("no instruction to clear"));
  } else {
    EXPECT_EQ(Errors, 0u) << Diagnostics;
  }
}

TEST_P(X86RegisterClearingTest, RequestedVectorWidthsFollowFunctionFeatures) {
  BitVector Set = requestedSet();
  EXPECT_EQ(Set.test(X86::XMM0), STI->hasSSE1());
  EXPECT_EQ(Set.test(X86::YMM0), STI->hasAVX());
  EXPECT_EQ(Set.test(X86::ZMM0), STI->hasAVX512());
  bool HasHighVectors = STI->is64Bit() && STI->hasAVX512();
  for (MCRegister Reg : {X86::XMM16, X86::YMM16, X86::ZMM16})
    EXPECT_EQ(Set.test(Reg), HasHighVectors) << TRI->getName(Reg);

  // Clearing selection must not reserve registers for ordinary allocation.
  const MachineRegisterInfo &MRI = MF->getRegInfo();
  for (MCRegister Reg : {X86::XMM0, X86::YMM0, X86::ZMM0})
    for (MCRegUnit Unit : TRI->regunits(Reg))
      EXPECT_FALSE(MRI.isReservedRegUnit(Unit));
}

TEST_P(X86RegisterClearingTest, ExplicitWideRequestsAreClearedOrReported) {
  auto &MBB = addExit();
  clear(MBB, regs({X86::YMM0, X86::ZMM0}));
  for (MCRegister Reg : {X86::YMM0, X86::ZMM0}) {
    EXPECT_EQ(cleared(MBB, Reg), STI->hasAVX()) << TRI->getName(Reg);
    EXPECT_EQ(reported(Reg), !STI->hasAVX()) << TRI->getName(Reg);
  }
  EXPECT_EQ(Errors, unsigned(!STI->hasAVX())) << Diagnostics;
}

TEST_P(X86RegisterClearingTest, UnavailableVectorNumbersAreReported) {
  auto &MBB = addExit();
  MCRegister Reg = STI->is64Bit() ? X86::XMM16 : X86::XMM8;
  clear(MBB, regs({Reg}));
  bool Available = STI->is64Bit() && STI->hasAVX512();
  EXPECT_EQ(cleared(MBB, Reg), Available);
  EXPECT_EQ(reported(Reg), !Available);
  EXPECT_EQ(Errors, unsigned(!Available)) << Diagnostics;
}

TEST_P(X86RegisterClearingTest, X87DepthUnknownIsAnError) {
  if (!hasX87AndMMX())
    GTEST_SKIP() << "needs x87 and MMX";
  // A trap does not record the live x87 stack, so the fill cannot be sized.
  auto &MBB = addExit(X86::TRAP);
  MCRegister GPR = STI->is64Bit() ? X86::RAX : X86::EAX;
  clear(MBB, regs({X86::FP0, X86::MM0, GPR}));

  EXPECT_EQ(Errors, 1u) << Diagnostics;
  EXPECT_THAT(Diagnostics, HasSubstr("stack depth is unknown"));
  EXPECT_EQ(count(MBB, X86::LD_F0), 0u);
  EXPECT_EQ(count(MBB, X86::MMX_EMMS), 0u);
  // The report does not suppress the rest of the clear.
  EXPECT_TRUE(cleared(MBB, GPR));
}

TEST_P(X86RegisterClearingTest, MMXUseEmptiesTheStackFirst) {
  if (!hasX87AndMMX())
    GTEST_SKIP() << "needs x87 and MMX";

  // No MMX write anywhere in the function: the stack is empty at a return.
  auto &Plain = addExit();
  clear(Plain, regs({X86::MM0}));
  EXPECT_EQ(count(Plain, X86::MMX_EMMS), 0u);
  EXPECT_EQ(count(Plain, X86::LD_F0), 8u);
  EXPECT_EQ(count(Plain, X86::ST_FPrr), 8u);

  // An MMX write leaves every x87 slot marked valid, so the fill is preceded
  // by emms. The clear at the other exit is not an MMX write.
  auto &Written = addExit();
  BuildMI(Written, Written.getFirstTerminator(), DebugLoc(),
          TII->get(X86::MMX_PXORrr), X86::MM0)
      .addReg(X86::MM0, RegState::Undef)
      .addReg(X86::MM0, RegState::Undef);
  clear(Written, regs({X86::MM0}));
  EXPECT_EQ(count(Written, X86::MMX_EMMS), 1u);
  EXPECT_EQ(count(Written, X86::LD_F0), 8u);
  auto EMMS = llvm::find_if(Written, [](const MachineInstr &MI) {
    return MI.getOpcode() == X86::MMX_EMMS;
  });
  ASSERT_NE(EMMS, Written.end());
  EXPECT_EQ(std::next(EMMS)->getOpcode(), X86::LD_F0);
  EXPECT_EQ(Errors, 0u) << Diagnostics;
}

TEST_P(X86RegisterClearingTest, UnknownRegisterIsReported) {
  auto &MBB = addExit();
  MCRegister GPR = STI->is64Bit() ? X86::RAX : X86::EAX;
  clear(MBB, regs({X86::EFLAGS, GPR}));

  EXPECT_EQ(Errors, 1u) << Diagnostics;
  EXPECT_TRUE(reported(X86::EFLAGS));
  EXPECT_THAT(Diagnostics, HasSubstr("does not know how to clear"));
  EXPECT_TRUE(cleared(MBB, GPR));
}

TEST_P(X86RegisterClearingTest, MissingInstructionIsReported) {
  if (STI->hasAVX512())
    GTEST_SKIP() << "all register clearing instructions are available";
  auto &MBB = addExit();
  BitVector Set = regs({X86::XMM16, X86::K0});
  if (!STI->hasSSE1())
    Set.set(X86::XMM0);
  if (!STI->hasX87() || STI->useSoftFloat())
    Set.set(X86::MM0);
  clear(MBB, Set);

  EXPECT_EQ(Errors, 1u) << Diagnostics;
  EXPECT_THAT(Diagnostics, HasSubstr("no instruction to clear"));
  for (MCRegister Reg : Set.set_bits()) {
    EXPECT_TRUE(reported(Reg)) << TRI->getName(Reg);
    EXPECT_FALSE(cleared(MBB, Reg)) << TRI->getName(Reg);
  }
}

// The coverage declaration the prologue/epilogue inserter consults agrees with
// what the emitter reports, for the widest request and for registers that only
// an explicit request reaches.
TEST_P(X86RegisterClearingTest, CoverageDeclarationMatchesEmission) {
  const TargetFrameLowering &TFI = *STI->getFrameLowering();
  BitVector Set = requestedSet();
  for (MCRegister Reg : {X86::XMM0, X86::YMM0, X86::ZMM0, X86::XMM16, X86::K0,
                         X86::MM0, X86::TMM0})
    Set.set(Reg);
  auto &MBB = addExit();
  clear(MBB, Set);

  for (MCRegister Reg : Set.set_bits())
    EXPECT_EQ(TFI.canZeroCallUsedReg(*MF, Reg), !reported(Reg))
        << TRI->getName(Reg);
}

TEST_P(X86RegisterClearingTest, OverlappingRequestsAreClearedOnce) {
  auto &MBB = addExit();
  BitVector Set = regs({X86::AL, X86::AH, X86::AX, X86::EAX});
  if (STI->is64Bit())
    Set.set(X86::RAX);
  if (STI->hasSSE1()) {
    Set.set(X86::XMM0);
    Set.set(X86::YMM0);
    Set.set(X86::ZMM0);
  }
  if (STI->hasAVX512()) {
    Set.set(X86::XMM16);
    Set.set(X86::YMM16);
    Set.set(X86::ZMM16);
  }
  clear(MBB, Set);

  EXPECT_EQ(count(MBB, X86::XOR32rr), 1u);
  EXPECT_EQ(count(MBB, X86::V_SET0), unsigned(STI->hasSSE1()));
  bool HasHighVectors = STI->hasAVX512() && STI->is64Bit();
  EXPECT_EQ(count(MBB, X86::AVX512_128_SET0), unsigned(HasHighVectors));
  bool NeedsDiagnostic = false;
  for (MCRegister Reg : Set.set_bits()) {
    bool WasCleared = cleared(MBB, Reg);
    NeedsDiagnostic |= !WasCleared;
    EXPECT_TRUE(WasCleared || reported(Reg)) << TRI->getName(Reg);
  }
  EXPECT_EQ(Errors, unsigned(NeedsDiagnostic)) << Diagnostics;
}

TEST_P(X86RegisterClearingTest, X87ReturnValueIsPreserved) {
  if (!hasX87AndMMX())
    GTEST_SKIP() << "needs x87 and MMX";
  auto &MBB = addExit();
  MBB.back().addOperand(*MF, MachineOperand::CreateReg(X86::ST0, false, true));
  clear(MBB, regs({X86::FP0, X86::MM0}));

  EXPECT_EQ(count(MBB, X86::LD_F0), 7u);
  EXPECT_EQ(count(MBB, X86::ST_FPrr), 7u);
  EXPECT_EQ(count(MBB, X86::MMX_EMMS), 0u);
  EXPECT_EQ(Errors, 0u) << Diagnostics;
}

TEST_P(X86RegisterClearingTest, LiveMMXValueIsNotOverwritten) {
  if (!hasX87AndMMX())
    GTEST_SKIP() << "needs x87 and MMX";
  auto &MBB = addExit();
  MBB.back().addOperand(*MF, MachineOperand::CreateReg(X86::MM0, false, true));
  clear(MBB, regs({X86::MM1}));

  EXPECT_EQ(Errors, 1u) << Diagnostics;
  EXPECT_THAT(Diagnostics, HasSubstr("live MMX"));
  EXPECT_EQ(count(MBB, X86::LD_F0), 0u);
  EXPECT_EQ(count(MBB, X86::MMX_EMMS), 0u);
}

TEST_P(X86RegisterClearingTest, UndefExitValuesDoNotPreventX87Clearing) {
  if (!hasX87AndMMX())
    GTEST_SKIP() << "needs x87 and MMX";
  auto &MBB = addExit();
  for (MCRegister Reg : {X86::ST7, X86::MM0}) {
    MachineOperand MO = MachineOperand::CreateReg(Reg, false, true);
    MO.setIsUndef();
    MBB.back().addOperand(*MF, MO);
  }
  clear(MBB, regs({X86::FP0, X86::MM1}));

  EXPECT_EQ(Errors, 0u) << Diagnostics;
  EXPECT_EQ(count(MBB, X86::LD_F0), 8u);
  EXPECT_EQ(count(MBB, X86::ST_FPrr), 8u);
}

TEST_P(X86RegisterClearingTest, MissingExitIsAnError) {
  if (!hasX87AndMMX())
    GTEST_SKIP() << "needs x87 and MMX";
  auto &MBB = addExit();
  MBB.back().eraseFromParent();
  const TargetFrameLowering &TFI = *STI->getFrameLowering();
  TFI.emitZeroCallUsedRegs(regs({X86::MM0}), MBB, MBB.end(), nullptr);

  EXPECT_EQ(Errors, 1u) << Diagnostics;
  EXPECT_THAT(Diagnostics, HasSubstr("stack depth is unknown"));
  EXPECT_EQ(count(MBB, X86::LD_F0), 0u);
}

INSTANTIATE_TEST_SUITE_P(
    Subtargets, X86RegisterClearingTest,
    testing::Values(
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+mmx", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+mmx,+avx", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+avx", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+avx512f", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+avx512f,+avx512vl",
                          nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu",
                          "+avx512f,+avx512bw,+avx512vl", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "-sse,-sse2", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "-mmx", nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "-x87,+mmx",
                          "'MM0, MM1, MM2, MM3, MM4, MM5, MM6, MM7'"},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+amx-tile,+avx512f",
                          nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+amx-tile,-avx",
                          nullptr},
        ClearingSubtarget{"x86_64-unknown-linux-gnu", "+soft-float", nullptr},
        ClearingSubtarget{"x86_64-pc-windows-msvc", "+avx512f", nullptr},
        ClearingSubtarget{"i386-pc-windows-msvc", "+sse2,+mmx", nullptr},
        ClearingSubtarget{"i386-unknown-linux-gnu", "", nullptr},
        ClearingSubtarget{"i386-unknown-linux-gnu", "+sse2,+mmx", nullptr},
        ClearingSubtarget{"i386-unknown-linux-gnu", "+avx512f,+avx512vl",
                          nullptr}),
    [](const testing::TestParamInfo<ClearingSubtarget> &Info) {
      std::string Name;
      for (char C : StringRef(Info.param.Triple))
        Name += std::isalnum(static_cast<unsigned char>(C)) ? C : '_';
      for (char C : StringRef(Info.param.Features)) {
        if (C == '+')
          Name += "_with_";
        else if (C == '-')
          Name += "_without_";
        else if (std::isalnum(static_cast<unsigned char>(C)))
          Name += C;
        else
          Name += '_';
      }
      return Name;
    });
} // namespace
