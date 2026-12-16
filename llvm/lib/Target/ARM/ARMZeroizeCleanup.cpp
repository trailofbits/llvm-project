//===-- ARMZeroizeCleanup.cpp - Fixed-frame EHABI clearing
//------------------===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#include "ARMZeroizeCleanup.h"
#include "ARMAsmPrinter.h"
#include "ARMFrameLowering.h"
#include "ARMMachineFunctionInfo.h"
#include "ARMSubtarget.h"
#include "MCTargetDesc/ARMAddressingModes.h"
#include "MCTargetDesc/ARMMCAsmInfo.h"
#include "llvm/CodeGen/MachineFrameInfo.h"
#include "llvm/CodeGen/MachineInstrBuilder.h"
#include "llvm/CodeGen/MachineRegisterInfo.h"
#include "llvm/IR/EHPersonalities.h"
#include "llvm/IR/Instructions.h"
#include "llvm/MC/MCContext.h"
#include "llvm/MC/MCInstBuilder.h"
#include "llvm/MC/MCStreamer.h"
#include "llvm/MC/MCSubtargetInfo.h"
#include "llvm/MC/MCSymbol.h"

using namespace llvm;

static bool hasGNUCleanupPersonality(const MachineFunction &MF) {
  const Function &F = MF.getFunction();
  return F.hasPersonalityFn() &&
         classifyEHPersonality(F.getPersonalityFn()) ==
             EHPersonality::GNU_CXX &&
         !MF.hasEHFunclets() && MF.getFilterIds().empty();
}

static bool hasIRCatchAndCleanupPads(const Function &F) {
  for (const BasicBlock &BB : F) {
    if (!BB.isEHPad())
      continue;
    const auto *LP = dyn_cast<LandingPadInst>(&*BB.getFirstNonPHIIt());
    if (!LP)
      return false;
    for (unsigned I = 0; I != LP->getNumClauses(); ++I)
      if (!LP->isCatch(I))
        return false;
  }
  return true;
}

static bool hasCatchAndCleanupPads(const MachineFunction &MF) {
  return hasGNUCleanupPersonality(MF) &&
         hasIRCatchAndCleanupPads(MF.getFunction()) &&
         llvm::all_of(MF.getLandingPads(), [](const LandingPadInfo &LP) {
           return llvm::all_of(LP.TypeIds, [](int ID) { return ID >= 0; });
         });
}

static bool hasCleanupTarget(const MachineFunction &MF) {
  const Function &F = MF.getFunction();
  const auto &STI = MF.getSubtarget<ARMSubtarget>();
  // The resume call is chosen from the triple, the unwind tables from the
  // exception model. The local personalities exist only as EHABI entries.
  return F.hasZeroizeStack() && F.getCallingConv() == CallingConv::C &&
         MF.getTarget().getMCAsmInfo().getExceptionHandlingType() ==
             ExceptionHandling::ARM &&
         STI.isTargetELF() && STI.hasV7Ops() && !STI.isMClass() &&
         !STI.isThumb1Only();
}

static bool hasCleanupLayout(const MachineFunction &MF) {
  const auto &STI = MF.getSubtarget<ARMSubtarget>();
  const auto &MFI = MF.getFrameInfo();
  // A frame pointer is admitted only as an alias of the static frame: it must
  // address its own save slot, which the AAPCS frame record does not promise.
  return !(STI.getFrameLowering()->hasFP(MF) && STI.createAAPCSFrameChain()) &&
         !MF.hasBBSections() && !MFI.hasVarSizedObjects() &&
         !MFI.hasOpaqueSPAdjustment() &&
         MFI.getMaxAlign() <= STI.getFrameLowering()->getStackAlign() &&
         !STI.getRegisterInfo()->hasStackRealignment(MF);
}

static bool hasCleanupEntryProtocol(const MachineFunction &MF) {
  const Function &F = MF.getFunction();
  return !F.hasFnAttribute(Attribute::SafeStack) && !F.isVarArg() &&
         !F.hasFnAttribute("interrupt") && !MF.shouldSplitStack() &&
         !F.hasFnAttribute("xray-instruction-threshold") &&
         F.getFnAttribute("function-instrument").getValueAsString() !=
             "xray-always";
}

/// The register holding this function's frame pointer, or no register for an
/// SP-based frame.
static MCRegister getCleanupFramePointer(const MachineFunction &MF) {
  const auto &STI = MF.getSubtarget<ARMSubtarget>();
  if (!STI.getFrameLowering()->hasFP(MF))
    return MCRegister();
  return STI.getFramePointerReg();
}

static bool hasCleanupRegisters(const MachineFunction &MF) {
  // Personality helpers borrow all these registers across runtime calls.
  // Restoring a platform-reserved register on return is not sufficient. The
  // function's own frame pointer is reserved only within its body; the helpers
  // save and restore it like any other callee-saved register.
  BitVector Reserved =
      MF.getRegInfo().reservedRegsFrozen()
          ? MF.getRegInfo().getReservedRegs()
          : MF.getSubtarget().getRegisterInfo()->getReservedRegs(MF);
  for (MCRegister R :
       {ARM::R0, ARM::R1, ARM::R2, ARM::R3, ARM::R4, ARM::R5, ARM::R6, ARM::R7,
        ARM::R8, ARM::R9, ARM::R10, ARM::R11, ARM::R12, ARM::LR})
    if (Reserved.test(R) && R != getCleanupFramePointer(MF))
      return false;
  return true;
}

static bool hasCleanupProtocol(const MachineFunction &MF) {
  return hasCleanupTarget(MF) && hasCleanupLayout(MF) &&
         hasCleanupEntryProtocol(MF) && hasCatchAndCleanupPads(MF) &&
         hasCleanupRegisters(MF);
}

static const Function *getCleanupCallee(const MachineInstr &MI) {
  for (const MachineOperand &MO : MI.operands())
    if (MO.isGlobal() && !MO.getOffset())
      return dyn_cast<Function>(MO.getGlobal());
  return nullptr;
}

static bool isCleanupDeclaration(const Function *Callee) {
  return Callee && Callee->getName() == "__cxa_end_cleanup" &&
         Callee->isDeclaration() && Callee->hasExternalLinkage() &&
         Callee->getCallingConv() == CallingConv::C && !Callee->isVarArg() &&
         Callee->getReturnType()->isVoidTy() && Callee->arg_empty();
}

bool llvm::isARMZeroizeCleanup(const MachineInstr &MI) {
  // On cores with a return-address predictor a direct call that does not
  // return is selected as BMOVPCB_CALL ("mov lr, pc; b") in ARM mode.
  static constexpr unsigned DirectCalls[] = {ARM::BL, ARM::tBL,
                                             ARM::BMOVPCB_CALL};
  if (!is_contained(DirectCalls, MI.getOpcode()) ||
      !MI.getParent()->succ_empty() || !hasCleanupProtocol(*MI.getMF()) ||
      !isCleanupDeclaration(getCleanupCallee(MI)))
    return false;
  // -trap-unreachable may put one trap after the noreturn call. No other
  // instruction may execute after the transfer to the carrier.
  unsigned Trap = MI.getMF()->getSubtarget<ARMSubtarget>().isThumb()
                      ? ARM::tTRAP
                      : ARM::TRAP;
  bool SawTrap = false;
  for (const MachineInstr &I :
       make_range(std::next(MI.getIterator()), MI.getParent()->instr_end())) {
    if (I.isMetaInstruction())
      continue;
    if (SawTrap || I.getOpcode() != Trap || I.isBundled())
      return false;
    SawTrap = true;
  }
  return llvm::any_of(MI.operands(),
                      [](const MachineOperand &MO) { return MO.isRegMask(); });
}

bool llvm::isARMZeroizeCleanupTransfer(const MachineInstr &MI) {
  return MI.getOpcode() == ARM::BX_ZEROIZE_CLEANUP ||
         MI.getOpcode() == ARM::tBX_ZEROIZE_CLEANUP;
}

bool llvm::hasARMZeroizeCleanup(const MachineFunction &MF) {
  for (const MachineBasicBlock &MBB : MF)
    for (const MachineInstr &MI : MBB)
      if (isARMZeroizeCleanupTransfer(MI) && hasARMZeroizeCleanupFrame(MF) &&
          hasARMZeroizeCleanupInterface(MI))
        return true;
  return false;
}

static int getCleanupSaveSlot(const MachineFrameInfo &MFI,
                              const CalleeSavedInfo &CSI) {
  static constexpr MCPhysReg SavedGPRs[] = {ARM::R4,  ARM::R5,  ARM::R6,
                                            ARM::R7,  ARM::R8,  ARM::R9,
                                            ARM::R10, ARM::R11, ARM::LR};
  if (CSI.isSpilledToReg() || !is_contained(SavedGPRs, CSI.getReg()))
    return -1;
  int64_t Offset = MFI.getObjectOffset(CSI.getFrameIdx());
  if (Offset >= 0 || Offset % 4 ||
      Offset < -4 * int64_t(MFI.getCalleeSavedInfo().size()))
    return -1;
  return (-Offset / 4) - 1;
}

static bool hasBoundedCleanupFrame(const MachineFrameInfo &MFI) {
  // Snapshot size depends on saved GPRs, not the original allocation. Keep the
  // initial unrolled clearing profile small. The helpers form offsets of up to
  // the frame size plus 16 with a single instruction; CleanupEmitter checks
  // that each one is a valid ARM modified immediate.
  return MFI.getStackSize() <= 224 && MFI.getStackSize() % 8 == 0 &&
         MFI.getCalleeSavedInfo().size() <= 9 &&
         MFI.getStackSize() >= 4 * MFI.getCalleeSavedInfo().size();
}

bool llvm::hasARMZeroizeCleanupFrame(const MachineFunction &MF) {
  const auto &MFI = MF.getFrameInfo();
  if (!hasBoundedCleanupFrame(MFI))
    return false;
  BitVector Slots(MFI.getCalleeSavedInfo().size());
  bool HasR4 = false, HasLR = false;
  MCRegister FP = getCleanupFramePointer(MF);
  bool HasFP = !FP;
  for (const CalleeSavedInfo &CSI : MFI.getCalleeSavedInfo()) {
    int Slot = getCleanupSaveSlot(MFI, CSI);
    if (Slot < 0 || Slots.test(Slot))
      return false;
    Slots.set(Slot);
    HasR4 |= CSI.getReg() == ARM::R4;
    HasLR |= CSI.getReg() == ARM::LR && Slot == 0;
    HasFP |= CSI.getReg() == FP;
  }
  return HasR4 && HasLR && HasFP;
}

MCSymbol *llvm::getARMZeroizeSymbol(const MachineFunction &MF, StringRef Kind) {
  return MF.getContext().getOrCreateSymbol(Twine(".Larm_zeroize_") + Kind +
                                           "_" + Twine(MF.getFunctionNumber()));
}

static SmallVector<const MachineInstr *, 3>
reachingDefinitions(const MachineInstr &MI, MCRegister Reg, unsigned Count) {
  SmallVector<const MachineInstr *, 3> Definitions;
  const auto *TRI = MI.getMF()->getSubtarget().getRegisterInfo();
  for (auto I = MI.getIterator(); I != MI.getParent()->begin();) {
    --I;
    if (I->modifiesRegister(Reg, TRI)) {
      Definitions.push_back(&*I);
      if (Definitions.size() == Count)
        break;
    }
  }
  return Definitions;
}

static bool hasAddressRegisterOperands(const MachineInstr &MI, MCRegister Reg,
                                       unsigned Count) {
  for (unsigned I = 0; I != Count; ++I) {
    const MachineOperand &MO = MI.getOperand(I);
    if (!MO.isReg() || MO.getReg() != Reg || MO.getSubReg())
      return false;
  }
  return true;
}

static bool hasAddressHalf(const MachineInstr &MI, unsigned Opcode,
                           MCRegister Reg, MCSymbol *Symbol, unsigned Index) {
  if (MI.getOpcode() != Opcode || MI.getNumOperands() <= Index + 1 ||
      !hasAddressRegisterOperands(MI, Reg, Index))
    return false;
  const auto &MO = MI.getOperand(Index);
  return MO.isMCSymbol() && MO.getMCSymbol() == Symbol &&
         MO.getTargetFlags() == 0 && MI.getOperand(Index + 1).isImm();
}

static bool hasAddressAddition(const MachineInstr &MI, MCRegister Reg,
                               bool Thumb) {
  if (MI.getOpcode() != (Thumb ? ARM::tPICADD : ARM::PICADD) ||
      MI.getNumOperands() < (Thumb ? 3U : 5U))
    return false;
  return hasAddressRegisterOperands(MI, Reg, 2) && MI.getOperand(2).isImm() &&
         MI.getOperand(2).getImm() >= 0 &&
         !MI.getMF()->getSubtarget().getInstrInfo()->isPredicated(MI);
}

static bool hasFixedAddress(const MachineInstr &MI, MCRegister Reg,
                            StringRef Kind) {
  auto Defs = reachingDefinitions(MI, Reg, 3);
  if (Defs.size() != 3)
    return false;
  const auto &Add = *Defs[0], &High = *Defs[1], &Low = *Defs[2];
  bool Thumb = MI.getMF()->getSubtarget<ARMSubtarget>().isThumb();
  MCSymbol *Symbol = getARMZeroizeSymbol(*MI.getMF(), Kind);
  unsigned LowOpcode = Thumb ? ARM::t2MOVi16_ga_pcrel : ARM::MOVi16_ga_pcrel;
  unsigned HighOpcode = Thumb ? ARM::t2MOVTi16_ga_pcrel : ARM::MOVTi16_ga_pcrel;
  if (!hasAddressAddition(Add, Reg, Thumb) ||
      !hasAddressHalf(Low, LowOpcode, Reg, Symbol, 1) ||
      !hasAddressHalf(High, HighOpcode, Reg, Symbol, 2))
    return false;
  return Low.getOperand(2).getImm() == High.getOperand(3).getImm() &&
         Low.getOperand(2).getImm() == Add.getOperand(2).getImm();
}

static bool hasZeroSelector(const MachineInstr &MI) {
  auto Definitions = reachingDefinitions(MI, ARM::R2, 1);
  if (Definitions.empty())
    return false;
  const auto &Def = *Definitions.front();
  static constexpr unsigned ZeroOpcodes[] = {ARM::MOVi, ARM::t2MOVi,
                                             ARM::t2MOVi16, ARM::tMOVi8};
  if (!is_contained(ZeroOpcodes, Def.getOpcode()) ||
      Def.getMF()->getSubtarget().getInstrInfo()->isPredicated(Def))
    return false;
  const auto &Value = Def.getOperand(Def.getNumExplicitDefs());
  return hasAddressRegisterOperands(Def, ARM::R2, 1) && Value.isImm() &&
         Value.getImm() == 0;
}

bool llvm::hasARMZeroizeCleanupInterface(const MachineInstr &MI) {
  const auto *TRI = MI.getMF()->getSubtarget().getRegisterInfo();
  // The call form was matched against the protocol when it was recognized. A
  // transfer may come from serialized MIR, so it is checked here.
  if (isARMZeroizeCleanupTransfer(MI) &&
      (!hasCleanupProtocol(*MI.getMF()) || !MI.getParent()->succ_empty() ||
       !MI.getOperand(0).isReg() || MI.getOperand(0).getReg() != ARM::R12))
    return false;
  for (MCRegister R : {ARM::R1, ARM::R2, ARM::R4, ARM::R12, ARM::LR})
    if (!MI.readsRegister(R, TRI))
      return false;
  // Validate reaching definitions even without assertions or when replaying
  // serialized MIR. Implicit uses alone do not establish the required values.
  return hasFixedAddress(MI, ARM::R1, "continuation") &&
         hasFixedAddress(MI, ARM::R12, "carrier") && hasZeroSelector(MI);
}

void llvm::lowerARMZeroizeCleanupExits(MachineFunction &MF) {
  if (!MF.getFunction().hasZeroizeStack())
    return;
  const auto &STI = MF.getSubtarget<ARMSubtarget>();
  const TargetInstrInfo &TII = *STI.getInstrInfo();
  for (MachineBasicBlock &MBB : MF) {
    auto Call = llvm::find_if(MBB, isARMZeroizeCleanup);
    if (Call == MBB.end() || !hasARMZeroizeCleanupFrame(MF) ||
        !hasARMZeroizeCleanupInterface(*Call))
      continue;
    // The carrier makes the runtime call. What leaves this function is a
    // branch that never returns, so it defines nothing and preserves nothing;
    // it keeps the registers the clearing sequence left live at the exit.
    auto Transfer =
        BuildMI(MBB, Call, Call->getDebugLoc(),
                TII.get(STI.isThumb() ? ARM::tBX_ZEROIZE_CLEANUP
                                      : ARM::BX_ZEROIZE_CLEANUP))
            .addReg(ARM::R12);
    for (const MachineOperand &MO : Call->operands())
      if (MO.isReg() && MO.isImplicit() && MO.isUse() &&
          MO.getReg() != ARM::R12)
        Transfer.addReg(MO.getReg(), RegState::Implicit);
    if (Call->shouldUpdateAdditionalCallInfo())
      MF.eraseAdditionalCallInfo(&*Call);
    // The carrier already traps if __cxa_end_cleanup returns. The branch
    // replacing the call is a barrier and must end the original block.
    for (MachineInstr &I :
         make_range(std::next(Call->getIterator()), MBB.instr_end()))
      if (I.getOpcode() == ARM::TRAP || I.getOpcode() == ARM::tTRAP) {
        I.eraseFromParent();
        break;
      }
    Call->eraseFromParent();
  }
}

namespace {
/// Emits the three ARM-mode routines that stand between a protected function's
/// erased frame and the unwinder. They are written as machine instructions so
/// that their whole allocation is known and erased: no compiler-generated
/// spill can appear after the final clear.
///
/// The function reaches the carrier with its callee-saved registers restored,
/// its frame erased and SP unchanged, R1 = &continuation, R2 = 0 and
/// R12 = &carrier. From there the unwinder sees two frames that never execute:
///
///   install       inside the carrier's unwind range. The personality reports
///                 this frame instead of installing the landing pad itself, so
///                 that the frame the unwinder remembers for the later resume
///                 belongs to the carrier.
///   continuation  inside the function's own unwind range, after its last
///                 instruction. Reaching it means the cleanup has finished and
///                 the frame is gone; the personality then unwinds from the
///                 carrier's record instead of the erased save slots.
///
/// carrier             Pushes the record {incoming R4, incoming LR, 0,
///                     &continuation}, points R4 at it and calls
///                     __cxa_end_cleanup. Its unwind recipe pops the last word
///                     into LR, which makes continuation the next frame. R4
///                     is not in the recipe, so the record address survives.
/// personality         The function's personality. See phase().
/// helper_personality  The carrier's personality. See helperPersonality().
///
/// Both personalities share one frame, built by enter() and erased by leave().
/// Offsets are from SP:
///
///    0        fifth argument of _Unwind_VRS_Get/Set: the address SP+48
///    8 .. 43  copy of the function's callee-save area, laid out so that its
///             CFA is SP+44; see snapshot()
///   48        value read or written by _Unwind_VRS_Get/Set
///   60 .. 95  this routine's own R4-R11 and LR
///
/// Register roles between enter() and leave():
///
///   R4   unwinder state, the first personality argument
///   R5   unwind control block, the second
///   R6   unwind context, the third
///   R7   PC of the frame being described, then the value for its LR slot
///   R8   SP the context must hold once this frame has been unwound
///   R9   virtual R4: the function's R4, or the address of the carrier's record
///   R10  scratch, and the temporary virtual SP for the replayed recipe
///   R11  scratch for compareSymbol()
///   R0-R3 and R12 are argument and call scratch.
class CleanupEmitter {
  MCStreamer &Out;
  MCContext &Ctx;
  ARMTargetStreamer &TS;
  MCSubtargetInfo STI;
  const MachineFunction &MF;
  SmallVector<MCRegister, 9> Saved = {ARM::R4,  ARM::R5,  ARM::R6,
                                      ARM::R7,  ARM::R8,  ARM::R9,
                                      ARM::R10, ARM::R11, ARM::LR};
  MCSymbol *Failure = nullptr;
  MCSymbol *Return = nullptr;

  void emit(const MCInst &MI) { Out.emitInstruction(MI, STI); }
  const MCExpr *ref(MCSymbol *Symbol) {
    return MCSymbolRefExpr::create(Symbol, Ctx);
  }
  MCSymbol *symbol(StringRef Kind) { return getARMZeroizeSymbol(MF, Kind); }
  void label(MCSymbol *Symbol) { Out.emitLabel(Symbol); }
  void mov(MCRegister Dst, MCRegister Src) {
    emit(MCInstBuilder(ARM::MOVr)
             .addReg(Dst)
             .addReg(Src)
             .addImm(ARMCC::AL)
             .addReg(0)
             .addReg(0));
  }
  /// MC takes an ARM modified immediate already encoded as a rotation and an
  /// eight-bit payload, which equals the value itself only below 256.
  static unsigned modImm(unsigned Value) {
    int Encoded = ARM_AM::getSOImmVal(Value);
    if (Encoded == -1)
      reportFatalInternalError(
          "ARM cleanup helper needs an unencodable immediate");
    return Encoded;
  }
  void imm(MCRegister Dst, unsigned Value) {
    emit(MCInstBuilder(ARM::MOVi)
             .addReg(Dst)
             .addImm(modImm(Value))
             .addImm(ARMCC::AL)
             .addReg(0)
             .addReg(0));
  }
  void arithmetic(unsigned Opcode, MCRegister Dst, MCRegister Src, unsigned N) {
    emit(MCInstBuilder(Opcode)
             .addReg(Dst)
             .addReg(Src)
             .addImm(modImm(N))
             .addImm(ARMCC::AL)
             .addReg(0)
             .addReg(0));
  }
  void memory(unsigned Opcode, MCRegister Reg, MCRegister Base, unsigned N) {
    assert(N < 4096 && "offset does not fit the imm12 addressing mode");
    emit(MCInstBuilder(Opcode)
             .addReg(Reg)
             .addReg(Base)
             .addImm(N)
             .addImm(ARMCC::AL)
             .addReg(0));
  }
  /// Load the address of \p Symbol, a label of this section. The assembler
  /// resolves the pair, so it leaves no MOVW/MOVT relocation and does not
  /// depend on the subtarget's "no-movt" setting.
  void address(MCRegister Reg, MCSymbol *Symbol) {
    MCSymbol *Here = Ctx.createTempSymbol("cleanup_pc");
    const MCExpr *Delta = MCBinaryExpr::createSub(
        ref(Symbol),
        MCBinaryExpr::createAdd(ref(Here), MCConstantExpr::create(8, Ctx), Ctx),
        Ctx);
    emit(MCInstBuilder(ARM::MOVi16)
             .addReg(Reg)
             .addExpr(ARM::createLower16(Delta, Ctx))
             .addImm(ARMCC::AL)
             .addReg(0)
             .addReg(0));
    emit(MCInstBuilder(ARM::MOVTi16)
             .addReg(Reg)
             .addReg(Reg)
             .addExpr(ARM::createUpper16(Delta, Ctx))
             .addImm(ARMCC::AL)
             .addReg(0)
             .addReg(0));
    label(Here);
    emit(MCInstBuilder(ARM::ADDrr)
             .addReg(Reg)
             .addReg(ARM::PC)
             .addReg(Reg)
             .addImm(ARMCC::AL)
             .addReg(0)
             .addReg(0));
  }
  void compare(MCRegister Reg, unsigned Value) {
    emit(MCInstBuilder(ARM::CMPri)
             .addReg(Reg)
             .addImm(modImm(Value))
             .addImm(ARMCC::AL)
             .addReg(0));
  }
  void compareSymbol(MCRegister Reg, MCSymbol *Symbol) {
    address(ARM::R11, Symbol);
    emit(MCInstBuilder(ARM::CMPrr)
             .addReg(Reg)
             .addReg(ARM::R11)
             .addImm(ARMCC::AL)
             .addReg(0));
  }
  void branch(MCSymbol *Dest, ARMCC::CondCodes CC = ARMCC::AL) {
    emit(MCInstBuilder(ARM::Bcc).addExpr(ref(Dest)).addImm(CC).addReg(
        CC == ARMCC::AL ? 0 : ARM::CPSR));
  }
  void call(StringRef Name) {
    emit(MCInstBuilder(ARM::BL).addExpr(ref(Ctx.getOrCreateSymbol(Name))));
  }
  /// These routines never pass through ARMSLSHardening, so a return emitted
  /// here carries the barrier that pass would have placed after it.
  void speculationBarrier() {
    const auto &Subtarget = MF.getSubtarget<ARMSubtarget>();
    if (!Subtarget.hardenSlsRetBr())
      return;
    if (Subtarget.hasSB()) {
      emit(MCInstBuilder(ARM::SB));
      return;
    }
    emit(MCInstBuilder(ARM::DSB).addImm(0xf));
    emit(MCInstBuilder(ARM::ISB).addImm(0xf));
  }
  /// Read core register \p Virtual of the unwind context into \p Dst.
  void get(unsigned Virtual, MCRegister Dst) {
    mov(ARM::R0, ARM::R6);
    imm(ARM::R1, 0);
    imm(ARM::R2, Virtual);
    imm(ARM::R3, 0);
    arithmetic(ARM::ADDri, ARM::R12, ARM::SP, 48);
    memory(ARM::STRi12, ARM::R12, ARM::SP, 0);
    call("_Unwind_VRS_Get");
    compare(ARM::R0, 0);
    branch(Failure, ARMCC::NE);
    memory(ARM::LDRi12, Dst, ARM::SP, 48);
  }
  /// Write \p Src to core register \p Virtual of the unwind context.
  void set(unsigned Virtual, MCRegister Src) {
    memory(ARM::STRi12, Src, ARM::SP, 48);
    mov(ARM::R0, ARM::R6);
    imm(ARM::R1, 0);
    imm(ARM::R2, Virtual);
    imm(ARM::R3, 0);
    arithmetic(ARM::ADDri, ARM::R12, ARM::SP, 48);
    memory(ARM::STRi12, ARM::R12, ARM::SP, 0);
    call("_Unwind_VRS_Set");
    compare(ARM::R0, 0);
    branch(Failure, ARMCC::NE);
  }
  /// Apply the unwind recipe of the frame the unwinder is processing.
  void unwindFrame() {
    mov(ARM::R0, ARM::R5);
    mov(ARM::R1, ARM::R6);
    call("__gnu_unwind_frame");
    compare(ARM::R0, 0);
    branch(Failure, ARMCC::NE);
  }
  void start(MCSymbol *Name) {
    Out.emitCodeAlignment(Align(4), STI);
    Out.emitSymbolAttribute(Name, MCSA_ELF_TypeFunction);
    label(Name);
    TS.emitFnStart();
  }
  void end(MCSymbol *Name) {
    TS.emitFnEnd();
    MCSymbol *End = Ctx.createTempSymbol();
    label(End);
    Out.emitELFSize(Name, MCBinaryExpr::createSub(ref(End), ref(Name), Ctx));
  }
  /// Build the 96-byte personality frame and keep the three arguments.
  void enter() {
    Failure = Ctx.createTempSymbol("cleanup_failure");
    Return = Ctx.createTempSymbol("cleanup_return");
    TS.emitRegSave(Saved, false);
    auto Push = MCInstBuilder(ARM::STMDB_UPD)
                    .addReg(ARM::SP)
                    .addReg(ARM::SP)
                    .addImm(ARMCC::AL)
                    .addReg(0);
    for (MCRegister R : Saved)
      Push.addReg(R);
    emit(Push);
    TS.emitPad(60);
    arithmetic(ARM::SUBri, ARM::SP, ARM::SP, 60);
    mov(ARM::R4, ARM::R0);
    mov(ARM::R5, ARM::R1);
    mov(ARM::R6, ARM::R2);
  }
  /// Return R0, erasing the frame, the scratch registers and the flags.
  void leave() {
    branch(Return);
    label(Failure);
    imm(ARM::R0, 9); // _URC_FAILURE
    label(Return);
    arithmetic(ARM::ADDri, ARM::R12, ARM::SP, 60);
    auto Restore =
        MCInstBuilder(ARM::LDMIA).addReg(ARM::R12).addImm(ARMCC::AL).addReg(0);
    for (MCRegister R : Saved)
      Restore.addReg(R);
    emit(Restore);
    imm(ARM::R1, 0);
    for (unsigned Offset = 0; Offset != 96; Offset += 4)
      memory(ARM::STRi12, ARM::R1, ARM::SP, Offset);
    for (MCRegister R : {ARM::R1, ARM::R2, ARM::R3, ARM::R12})
      imm(R, 0);
    emit(MCInstBuilder(ARM::MSR)
             .addImm(8)
             .addReg(ARM::R1)
             .addImm(ARMCC::AL)
             .addReg(0));
    arithmetic(ARM::ADDri, ARM::SP, ARM::SP, 96);
    emit(MCInstBuilder(ARM::BX).addReg(ARM::LR));
    speculationBarrier();
  }
  /// Give the function's unwind recipe a copy of its save slots to read, with
  /// LR taken from R7 and R4 from R9, and leave the matching virtual SP in R10.
  void snapshot() {
    const auto &MFI = MF.getFrameInfo();
    // Map the original save slots onto a bounded private interval ending at
    // SP+44. The unwind recipe adjusts virtual SP before accessing those slots.
    for (const CalleeSavedInfo &CSI : MFI.getCalleeSavedInfo()) {
      MCRegister R = CSI.getReg();
      MCRegister Value = R == ARM::LR ? ARM::R7 : ARM::R9;
      if (R != ARM::LR && R != ARM::R4) {
        get(Ctx.getRegisterInfo()->getEncodingValue(R), ARM::R10);
        Value = ARM::R10;
      }
      memory(ARM::STRi12, Value, ARM::SP,
             44 + MFI.getObjectOffset(CSI.getFrameIdx()));
    }
    // The prologue leaves a frame pointer addressing its own save slot, and
    // the unwind recipe restarts virtual SP from it. Point it at the copy of
    // that slot so the recipe never rereads the erased frame. The value just
    // captured above is what the recipe then restores.
    if (MCRegister FP = getCleanupFramePointer(MF))
      for (const CalleeSavedInfo &CSI : MFI.getCalleeSavedInfo())
        if (CSI.getReg() == FP) {
          arithmetic(ARM::ADDri, ARM::R10, ARM::SP,
                     44 + MFI.getObjectOffset(CSI.getFrameIdx()));
          set(Ctx.getRegisterInfo()->getEncodingValue(FP), ARM::R10);
        }
    unsigned Size = MFI.getStackSize();
    arithmetic(Size > 44 ? ARM::SUBri : ARM::ADDri, ARM::R10, ARM::SP,
               Size > 44 ? Size - 44 : 44 - Size);
  }
  void wipeCompletedCarrier() {
    MCSymbol *Done = Ctx.createTempSymbol("cleanup_carrier_done");
    compare(ARM::R11, 0);
    branch(Done, ARMCC::EQ);
    arithmetic(ARM::ANDri, ARM::R10, ARM::R4, 3);
    compare(ARM::R10, 1); // _US_UNWIND_FRAME_STARTING, including forced unwind.
    branch(Done, ARMCC::NE);
    imm(ARM::R10, 0);
    for (unsigned Offset = 0; Offset != 16; Offset += 4)
      memory(ARM::STRi12, ARM::R10, ARM::R11, Offset);
    label(Done);
  }
  /// The function's personality. Three cases, all ending at Step, which replays
  /// the function's own recipe against the snapshot and then installs R8 as SP:
  ///
  ///   PC == continuation  The carrier has been unwound and R4 addresses its
  ///                       record. Take the function's R4 and LR from it and
  ///                       step to the caller, whose SP is the record address
  ///                       plus 16 plus the frame size.
  ///   resuming, any PC    An unwinder that resumes with the PC it installed
  ///                       calls this personality directly, with R4 already
  ///                       addressing the record. Step to continuation and
  ///                       leave R4 alone; the next call takes the case above.
  ///   otherwise           Ask __gxx_personality_v0. If it installs a cleanup,
  ///                       park the landing pad in virtual R2 and step to
  ///                       install; the helper personality completes it.
  void phase() {
    MCSymbol *Name = symbol("personality");
    start(Name);
    enter();
    MCSymbol *Completed = Ctx.createTempSymbol("cleanup_completed");
    MCSymbol *Resume = Ctx.createTempSymbol("cleanup_resume");
    MCSymbol *Step = Ctx.createTempSymbol("cleanup_step");
    get(15, ARM::R7);
    get(13, ARM::R8);
    get(4, ARM::R9);
    arithmetic(ARM::BICri, ARM::R10, ARM::R7, 1);
    compareSymbol(ARM::R10, symbol("continuation"));
    imm(ARM::R11, 0);
    branch(Completed, ARMCC::EQ);
    arithmetic(ARM::ANDri, ARM::R10, ARM::R4, 3);
    compare(ARM::R10, 2); // _US_UNWIND_FRAME_RESUME
    branch(Resume, ARMCC::EQ);
    mov(ARM::R0, ARM::R4);
    mov(ARM::R1, ARM::R5);
    mov(ARM::R2, ARM::R6);
    call("__gxx_personality_v0");
    compare(ARM::R0, 7); // _URC_INSTALL_CONTEXT
    branch(Return, ARMCC::NE);
    get(1, ARM::R10);
    compare(ARM::R10, 0);
    branch(Failure, ARMCC::LT); // Exception filters are not supported.
    // VRS_Get clobbers R0. Preserve the selected catching frame without
    // stepping it: phase 1 may already have identified it as the exception
    // barrier.
    imm(ARM::R0, 7); // _URC_INSTALL_CONTEXT
    branch(Return, ARMCC::NE);
    get(15, ARM::R7);
    get(13, ARM::R8);
    get(4, ARM::R9);
    set(2, ARM::R7);
    address(ARM::R7, symbol("install"));
    branch(Step);
    label(Completed);
    mov(ARM::R11, ARM::R9);
    arithmetic(ARM::ADDri, ARM::R8, ARM::R9,
               MF.getFrameInfo().getStackSize() + 16);
    memory(ARM::LDRi12, ARM::R7, ARM::R9, 4);
    memory(ARM::LDRi12, ARM::R9, ARM::R9, 0);
    branch(Step);
    label(Resume);
    arithmetic(ARM::ADDri, ARM::R8, ARM::R9, 16);
    memory(ARM::LDRi12, ARM::R7, ARM::R9, 12);
    label(Step);
    snapshot();
    set(13, ARM::R10);
    unwindFrame();
    set(13, ARM::R8);
    // The carrier recipe has consumed the continuation and the original frame
    // recipe has now installed the caller context. A virtual walk must leave
    // the record intact for the real unwind.
    wipeCompletedCarrier();
    imm(ARM::R0, 8); // _URC_CONTINUE_UNWIND
    leave();
    end(Name);
  }
  /// The carrier's personality. At install on a first visit it moves the
  /// landing pad parked in virtual R2 into PC and installs the context.
  /// Otherwise, which is how an unwinder that resumes with the personality it
  /// cached at install arrives, it unwinds the carrier's frame.
  void helperPersonality() {
    MCSymbol *Name = symbol("helper_personality");
    start(Name);
    enter();
    MCSymbol *Step = Ctx.createTempSymbol("helper_step");
    get(15, ARM::R7);
    arithmetic(ARM::ANDri, ARM::R8, ARM::R4, 3);
    compare(ARM::R8, 1); // _US_UNWIND_FRAME_STARTING
    branch(Step, ARMCC::NE);
    arithmetic(ARM::BICri, ARM::R7, ARM::R7, 1);
    compareSymbol(ARM::R7, symbol("install"));
    branch(Step, ARMCC::NE);
    get(2, ARM::R7);
    set(15, ARM::R7);
    imm(ARM::R0, 7);
    branch(Return);
    label(Step);
    unwindFrame();
    imm(ARM::R0, 8);
    leave();
    end(Name);
  }
  void carrier() {
    MCSymbol *Name = symbol("carrier");
    start(Name);
    MCSymbol *Physical = Ctx.createTempSymbol("physical_carrier");
    // Return-PC lookup adjusts by one byte, so install needs an instruction of
    // this routine in front of it. Neither it nor install executes.
    branch(Physical);
    emit(MCInstBuilder(ARM::HINT).addImm(0).addImm(ARMCC::AL).addReg(0));
    label(symbol("install"));
    emit(MCInstBuilder(ARM::UDF).addImm(0));
    label(Physical);
    SmallVector<MCRegister, 1> LR = {ARM::LR};
    TS.emitRegSave(LR, false);
    TS.emitPad(12);
    arithmetic(ARM::SUBri, ARM::SP, ARM::SP, 16);
    for (auto [R, Offset] : {std::pair(ARM::R4, 0), std::pair(ARM::LR, 4),
                             std::pair(ARM::R2, 8), std::pair(ARM::R1, 12)})
      memory(ARM::STRi12, R, ARM::SP, Offset);
    mov(ARM::R4, ARM::SP);
    imm(ARM::R1, 0);
    imm(ARM::R12, 0);
    call("__cxa_end_cleanup");
    emit(MCInstBuilder(ARM::UDF).addImm(0));
    TS.emitPersonality(symbol("helper_personality"));
    TS.emitHandlerData();
    end(Name);
  }

public:
  CleanupEmitter(MCStreamer &Out, const MachineFunction &MF)
      : Out(Out), Ctx(Out.getContext()),
        TS(static_cast<ARMTargetStreamer &>(*Out.getTargetStreamer())),
        STI(MF.getSubtarget()), MF(MF) {
    if (STI.hasFeature(ARM::ModeThumb))
      STI.ToggleFeature(ARM::ModeThumb);
  }
  void run() {
    TS.emitCode32();
    carrier();
    phase();
    helperPersonality();
  }
};
} // namespace

void ARMAsmPrinter::emitZeroizeCleanupContinuation() {
  if (!hasARMZeroizeCleanup(*MF))
    return;
  // Return-PC lookup adjusts by one byte. Keep the preceding instruction in
  // this original function's EHABI range, even though neither executes.
  emitAlignment(Align(4));
  bool Thumb = AFI->isThumbFunction();
  EmitToStreamer(*OutStreamer, MCInstBuilder(Thumb ? ARM::t2HINT : ARM::HINT)
                                   .addImm(0)
                                   .addImm(ARMCC::AL)
                                   .addReg(0));
  OutStreamer->emitLabel(getARMZeroizeSymbol(*MF, "continuation"));
  EmitToStreamer(*OutStreamer,
                 MCInstBuilder(Thumb ? ARM::t2UDF : ARM::UDF).addImm(0));
}

void ARMAsmPrinter::emitZeroizeCleanupHelpers() {
  OutStreamer->switchSection(&CurrentFnSym->getSection());
  CleanupEmitter(*OutStreamer, *MF).run();
}
