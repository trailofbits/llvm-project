//===- PrologEpilogInserter.cpp - Insert Prolog/Epilog code in function ---===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
//
// This pass is responsible for finalizing the functions frame layout, saving
// callee saved registers, and for emitting prolog & epilog code for the
// function.
//
// This pass must be run after register allocation.  After this pass is
// executed, it is illegal to construct MO_FrameIndex operands.
//
//===----------------------------------------------------------------------===//

#include "RegisterClearing.h"
#include "llvm/ADT/ArrayRef.h"
#include "llvm/ADT/BitVector.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SetVector.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/ADT/SmallSet.h"
#include "llvm/ADT/SmallVector.h"
#include "llvm/ADT/Statistic.h"
#include "llvm/Analysis/OptimizationRemarkEmitter.h"
#include "llvm/CodeGen/LivePhysRegs.h"
#include "llvm/CodeGen/MachineBasicBlock.h"
#include "llvm/CodeGen/MachineDominators.h"
#include "llvm/CodeGen/MachineFrameInfo.h"
#include "llvm/CodeGen/MachineFunction.h"
#include "llvm/CodeGen/MachineFunctionPass.h"
#include "llvm/CodeGen/MachineInstr.h"
#include "llvm/CodeGen/MachineLoopInfo.h"
#include "llvm/CodeGen/MachineModuleInfo.h"
#include "llvm/CodeGen/MachineOperand.h"
#include "llvm/CodeGen/MachineOptimizationRemarkEmitter.h"
#include "llvm/CodeGen/MachineRegisterInfo.h"
#include "llvm/CodeGen/PEI.h"
#include "llvm/CodeGen/RegisterClassInfo.h"
#include "llvm/CodeGen/RegisterScavenging.h"
#include "llvm/CodeGen/TargetFrameLowering.h"
#include "llvm/CodeGen/TargetInstrInfo.h"
#include "llvm/CodeGen/TargetLowering.h"
#include "llvm/CodeGen/TargetOpcodes.h"
#include "llvm/CodeGen/TargetRegisterInfo.h"
#include "llvm/CodeGen/TargetSubtargetInfo.h"
#include "llvm/CodeGen/WinEHFuncInfo.h"
#include "llvm/IR/Attributes.h"
#include "llvm/IR/CallingConv.h"
#include "llvm/IR/DebugInfoMetadata.h"
#include "llvm/IR/DiagnosticInfo.h"
#include "llvm/IR/EHPersonalities.h"
#include "llvm/IR/Function.h"
#include "llvm/IR/GlobalValue.h"
#include "llvm/IR/InlineAsm.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/RuntimeLibcalls.h"
#include "llvm/InitializePasses.h"
#include "llvm/Pass.h"
#include "llvm/Support/CodeGen.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Support/ErrorHandling.h"
#include "llvm/Support/FormatVariadic.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Target/TargetMachine.h"
#include "llvm/Target/TargetOptions.h"
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <iterator>
#include <limits>
#include <utility>
#include <vector>

using namespace llvm;

#define DEBUG_TYPE "prolog-epilog"

using MBBVector = SmallVector<MachineBasicBlock *, 4>;

STATISTIC(NumLeafFuncWithSpills, "Number of leaf functions with CSRs");
STATISTIC(NumFuncSeen, "Number of functions seen in PEI");

// Prints the clearing sequence at each in-scope exit. Not gated on assertions
// or statistics: the order is the property being enforced, so it has to be
// checkable in the configuration a release compiler ships in.
static cl::opt<bool> PrintClearingSequence(
    "pei-print-clearing-sequence", cl::Hidden,
    cl::desc("Print the clearing sequence emitted at each in-scope exit, in "
             "the order its steps run"));

namespace {

//===----------------------------------------------------------------------===//
// The clearing sequence.
//
// Emit ClearStack, ClearRegisters, then ClearFlags at each enforceable exit.
// Stack clearing can leave sensitive data in scratch registers; register
// clearing must follow it, and flag clearing must follow all flag-writing
// steps. A future stack clear may need to run before the epilogue, while the
// frame is addressable, but must preserve this emission order.
//
// All steps use the exits selected by getEnforceableExit(). Their selection and
// placement must depend only on attributes, target capabilities, and control
// flow, never on secret values.
//===----------------------------------------------------------------------===//

/// One step of the clearing sequence. The order is not this enumeration's
/// order but ClearingSequence's; see the comment above.
enum class ClearingStep {
  /// Clear the stack frame, for "zeroize-stack".
  ClearStack,

  /// Clear the call-used registers, for "zero-call-used-regs".
  ClearRegisters,

  /// Clear non-allocatable condition state, for "zeroize-flags".
  ClearFlags,
};

/// The steps of the clearing sequence, in the order they run at every in-scope
/// exit. This array is the order: it is what the emission walks and what the
/// tests pin.
constexpr ClearingStep ClearingSequence[] = {
    ClearingStep::ClearStack,
    ClearingStep::ClearRegisters,
    ClearingStep::ClearFlags,
};

/// What a step of the sequence does in a given function.
enum class ClearingDisposition {
  /// The function did not ask for this step.
  NotRequested,

  /// The function asked for it and the target cannot do it. The request has
  /// been reported; nothing is emitted.
  Unsupported,

  /// The step emits at every in-scope exit.
  Emit,
};

/// What each step of the sequence does in one function, decided once and before
/// any of it is emitted, because the sequence must be the same at every exit.
///
/// Which steps run is the function's to decide. What a step covers is not: a
/// clear can only cover registers dead where it runs, and that differs per
/// exit. So the plan holds just the mode's function-wide choice of registers;
/// the rest is settled per exit. See computeRegsToClearAtExit.
struct ExitClearingPlan {
  ClearingDisposition Stack = ClearingDisposition::NotRequested;
  ClearingDisposition Registers = ClearingDisposition::NotRequested;
  ClearingDisposition Flags = ClearingDisposition::NotRequested;

  /// The registers ClearRegisters may clear anywhere in the function: what the
  /// mode selects, less what the function must preserve at every exit. Not the
  /// set cleared at any one exit, which is this less what that exit needs.
  BitVector CandidateRegsToZero;

  ClearingDisposition dispositionOf(ClearingStep Step) const {
    switch (Step) {
    case ClearingStep::ClearStack:
      return Stack;
    case ClearingStep::ClearRegisters:
      return Registers;
    case ClearingStep::ClearFlags:
      return Flags;
    }
    llvm_unreachable("unhandled ClearingStep");
  }

  bool anyStepEmits() const {
    return any_of(ClearingSequence, [this](ClearingStep Step) {
      return dispositionOf(Step) == ClearingDisposition::Emit;
    });
  }
};

/// The name of \p Step, as printed by -pei-print-clearing-sequence.
StringRef getClearingStepName(ClearingStep Step) {
  switch (Step) {
  case ClearingStep::ClearStack:
    return "clear-stack";
  case ClearingStep::ClearRegisters:
    return "clear-registers";
  case ClearingStep::ClearFlags:
    return "clear-flags";
  }
  llvm_unreachable("unhandled ClearingStep");
}

/// The name of \p D, as printed by -pei-print-clearing-sequence.
StringRef getClearingDispositionName(ClearingDisposition D) {
  switch (D) {
  case ClearingDisposition::NotRequested:
    return "not-requested";
  case ClearingDisposition::Unsupported:
    return "unsupported";
  case ClearingDisposition::Emit:
    return "emitted";
  }
  llvm_unreachable("unhandled ClearingDisposition");
}

class PEIImpl {
  RegScavenger *RS = nullptr;

  // Save and Restore blocks of the current function. Typically there is a
  // single save block, unless Windows EH funclets are involved.
  MBBVector SaveBlocks;
  MBBVector RestoreBlocks;

  // Flag to control whether to use the register scavenger to resolve
  // frame index materialization registers. Set according to
  // TRI->requiresFrameIndexScavenging() for the current function.
  bool FrameIndexVirtualScavenging = false;

  // Flag to control whether the scavenger should be passed even though
  // FrameIndexVirtualScavenging is used.
  bool FrameIndexEliminationScavenging = false;

  // Emit remarks.
  MachineOptimizationRemarkEmitter *ORE = nullptr;

  void calculateCallFrameInfo(MachineFunction &MF);
  void calculateSaveRestoreBlocks(MachineFunction &MF);
  void spillCalleeSavedRegs(MachineFunction &MF);

  void calculateFrameObjectOffsets(MachineFunction &MF);
  void replaceFrameIndices(MachineFunction &MF);
  void replaceFrameIndices(MachineBasicBlock *BB, MachineFunction &MF,
                           int &SPAdj);
  // Frame indices in debug values are encoded in a target independent
  // way with simply the frame index and offset rather than any
  // target-specific addressing mode.
  bool replaceFrameIndexDebugInstr(MachineFunction &MF, MachineInstr &MI,
                                   unsigned OpIdx, int SPAdj = 0);
  // Does same as replaceFrameIndices but using the backward MIR walk and
  // backward register scavenger walk.
  void replaceFrameIndicesBackward(MachineFunction &MF);
  void replaceFrameIndicesBackward(MachineBasicBlock *BB, MachineFunction &MF,
                                   int &SPAdj);

  void insertPrologEpilogCode(MachineFunction &MF);
  void insertClearingSequences(MachineFunction &MF);
  void planClearingSequence(MachineFunction &MF, ExitClearingPlan &Plan);
  ClearingDisposition planClearStack(MachineFunction &MF);
  ClearingDisposition planClearRegisters(MachineFunction &MF,
                                         BitVector &CandidateRegsToZero);
  ClearingDisposition planClearRegistersForScratch(
      MachineFunction &MF, BitVector &CandidateRegsToZero);
  void emitClearingStep(ClearingStep Step, const ExitClearingPlan &Plan,
                        MachineBasicBlock &MBB,
                        MachineBasicBlock::iterator &InsertPt,
                        MachineInstr &ExitMI, BitVector &ScratchRegs,
                        const BitVector &FlagsScratchRegs);
  void diagnoseIgnoredZeroizeRequestsOnNakedFunction(MachineFunction &MF);

public:
  PEIImpl(MachineOptimizationRemarkEmitter *ORE) : ORE(ORE) {}
  bool run(MachineFunction &MF);
};

class PEILegacy : public MachineFunctionPass {
public:
  static char ID;

  PEILegacy() : MachineFunctionPass(ID) {}

  void getAnalysisUsage(AnalysisUsage &AU) const override;

  /// runOnMachineFunction - Insert prolog/epilog code and replace abstract
  /// frame indexes with appropriate references.
  bool runOnMachineFunction(MachineFunction &MF) override;
};

} // end anonymous namespace

char PEILegacy::ID = 0;

char &llvm::PrologEpilogCodeInserterID = PEILegacy::ID;

INITIALIZE_PASS_BEGIN(PEILegacy, DEBUG_TYPE, "Prologue/Epilogue Insertion",
                      false, false)
INITIALIZE_PASS_DEPENDENCY(MachineLoopInfoWrapperPass)
INITIALIZE_PASS_DEPENDENCY(MachineDominatorTreeWrapperPass)
INITIALIZE_PASS_DEPENDENCY(MachineOptimizationRemarkEmitterPass)
INITIALIZE_PASS_END(PEILegacy, DEBUG_TYPE,
                    "Prologue/Epilogue Insertion & Frame Finalization", false,
                    false)

MachineFunctionPass *llvm::createPrologEpilogInserterPass() {
  return new PEILegacy();
}

STATISTIC(NumBytesStackSpace,
          "Number of bytes used for stack in all functions");

void PEILegacy::getAnalysisUsage(AnalysisUsage &AU) const {
  // A stack-clearing target may insert loop blocks.
  AU.addRequired<MachineOptimizationRemarkEmitterPass>();
  MachineFunctionPass::getAnalysisUsage(AU);
}

/// StackObjSet - A set of stack object indexes
using StackObjSet = SmallSetVector<int, 8>;

using SavedDbgValuesMap =
    SmallDenseMap<MachineBasicBlock *, SmallVector<MachineInstr *, 4>, 4>;

/// Stash DBG_VALUEs that describe parameters and which are placed at the start
/// of the block. Later on, after the prologue code has been emitted, the
/// stashed DBG_VALUEs will be reinserted at the start of the block.
static void stashEntryDbgValues(MachineBasicBlock &MBB,
                                SavedDbgValuesMap &EntryDbgValues) {
  SmallVector<const MachineInstr *, 4> FrameIndexValues;

  for (auto &MI : MBB) {
    if (!MI.isDebugInstr())
      break;
    if (!MI.isDebugValue() || !MI.getDebugVariable()->isParameter())
      continue;
    if (any_of(MI.debug_operands(),
               [](const MachineOperand &MO) { return MO.isFI(); })) {
      // We can only emit valid locations for frame indices after the frame
      // setup, so do not stash away them.
      FrameIndexValues.push_back(&MI);
      continue;
    }
    const DILocalVariable *Var = MI.getDebugVariable();
    const DIExpression *Expr = MI.getDebugExpression();
    auto Overlaps = [Var, Expr](const MachineInstr *DV) {
      return Var == DV->getDebugVariable() &&
             Expr->fragmentsOverlap(DV->getDebugExpression());
    };
    // See if the debug value overlaps with any preceding debug value that will
    // not be stashed. If that is the case, then we can't stash this value, as
    // we would then reorder the values at reinsertion.
    if (llvm::none_of(FrameIndexValues, Overlaps))
      EntryDbgValues[&MBB].push_back(&MI);
  }

  // Remove stashed debug values from the block.
  if (auto It = EntryDbgValues.find(&MBB); It != EntryDbgValues.end())
    for (auto *MI : It->second)
      MI->removeFromParent();
}

/// Keep the false path intact, including explicit branches or further
/// conditional returns. Branch around the new epilogue before it can change
/// either the predicate or an operand of the continuation.
static bool unpredicateClearingReturn(MachineInstr &Ret,
                                      const TargetFrameLowering &TFI) {
  MachineBasicBlock &MBB = *Ret.getParent();
  MachineFunction &MF = *MBB.getParent();
  if (MBB.getFirstInstrTerminator() != Ret.getIterator() ||
      MBB.hasEHPadSuccessor())
    return false;
  auto After = std::next(Ret.getIterator());
  if (llvm::all_of(make_range(After, MBB.instr_end()),
                   [](const MachineInstr &MI) { return MI.isDebugInstr(); }) &&
      (MBB.succ_size() != 1 || MBB.getNextNode() != *MBB.succ_begin()))
    return false;
  MachineBasicBlock *Continue = MF.CreateMachineBasicBlock(MBB.getBasicBlock());
  if (!TFI.branchAroundZeroizeReturn(Ret, *Continue)) {
    MF.deleteMachineBasicBlock(Continue);
    return false;
  }
  MF.insert(std::next(MBB.getIterator()), Continue);
  Continue->setSectionID(MBB.getSectionID());
  Continue->splice(Continue->end(), &MBB, After, MBB.end());
  Continue->transferSuccessorsAndUpdatePHIs(&MBB);
  MBB.addSuccessor(Continue);
  if (MF.getProperties().hasTracksLiveness())
    recomputeLiveIns(*Continue);
  return true;
}

static bool splitClearingReturn(MachineInstr &Ret,
                                const TargetFrameLowering &TFI) {
  MachineBasicBlock &MBB = *Ret.getParent();
  MachineFunction &MF = *MBB.getParent();
  const auto &TII = *MF.getSubtarget().getInstrInfo();
  if (Ret.isBundled())
    return false;
  for (const MachineInstr &MI :
       make_range(MBB.getFirstTerminator(), MachineBasicBlock::iterator(Ret)))
    if (!MI.isDebugInstr() && (!MI.isConditionalBranch() || MI.isBundled()))
      return false;
  if (TII.isPredicated(Ret)) {
    if (!unpredicateClearingReturn(Ret, TFI))
      return false;
  } else if (!llvm::all_of(
                 make_range(std::next(Ret.getIterator()), MBB.instr_end()),
                 [](const MachineInstr &MI) { return MI.isDebugInstr(); })) {
    return false;
  }

  // Every original internal edge is taken before the return. The newly
  // explicit fallthrough edge represents leaving the function. The previous
  // probabilities had no entry for that edge.
  MachineBasicBlock *Exit = MF.CreateMachineBasicBlock(MBB.getBasicBlock());
  MF.insert(std::next(MBB.getIterator()), Exit);
  Exit->setSectionID(MBB.getSectionID());
  // isReturnBlock() examines the last instruction when selecting the CSR
  // restores. Keep any trailing debug records with this exit, before RET.
  Exit->splice(Exit->end(), &MBB, std::next(Ret.getIterator()), MBB.end());
  Exit->splice(Exit->end(), &MBB, Ret.getIterator());
  MBB.addSuccessorWithoutProb(Exit);
  if (MF.getProperties().hasTracksLiveness())
    recomputeLiveIns(*Exit);
  return true;
}

static void separateClearingReturns(MachineFunction &MF) {
  const Function &F = MF.getFunction();
  if (F.hasFnAttribute(Attribute::Naked) ||
      (!F.hasZeroizeStack() && !F.hasFnAttribute("zeroize-flags") &&
       getZeroCallUsedRegsKind(F) ==
           ZeroCallUsedRegs::ZeroCallUsedRegsKind::Skip))
    return;
  const auto &TFI = *MF.getSubtarget().getFrameLowering();
  const auto &TII = *MF.getSubtarget().getInstrInfo();
  // Visit new continuation blocks as well: more than one predicated return
  // can occur in a single terminator sequence.
  for (MachineBasicBlock &MBB : MF) {
    auto End = MBB.instr_end();
    auto Ret = llvm::find_if(make_range(MBB.getFirstInstrTerminator(), End),
                             [&](const MachineInstr &MI) {
                               return TFI.isOrdinaryZeroizeReturn(MI);
                             });
    if (Ret == End)
      continue;
    if (MBB.succ_empty() && (!TII.isPredicated(*Ret) ||
                             llvm::none_of(make_range(std::next(Ret), End),
                                           [](const MachineInstr &MI) {
                                             return MI.isTerminator() &&
                                                    !MI.isMetaInstruction();
                                           })))
      continue;
    if (!splitClearingReturn(*Ret, TFI)) {
      F.getContext().diagnose(DiagnosticInfoUnsupported{
          F, "cannot separate ordinary return from in-function control flow "
             "for clearing"});
      continue;
    }
    // Shrink wrapping selected its save/restore points for the old CFG. Use
    // the entry and the real return blocks for this function's frame.
    MF.getFrameInfo().setSavePoints(SaveRestorePoints());
    MF.getFrameInfo().setRestorePoints(SaveRestorePoints());
  }
}

bool PEIImpl::run(MachineFunction &MF) {
  NumFuncSeen++;
  const Function &F = MF.getFunction();
  const TargetRegisterInfo *TRI = MF.getSubtarget().getRegisterInfo();
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();

  // Split before selecting CSR and frame save/restore blocks: neither an
  // epilogue nor a clearing sequence may run on an internal continuation.
  separateClearingReturns(MF);
  RS = TRI->requiresRegisterScavenging(MF) ? new RegScavenger() : nullptr;
  FrameIndexVirtualScavenging = TRI->requiresFrameIndexScavenging(MF);

  // Spill frame pointer and/or base pointer registers if they are clobbered.
  // It is placed before call frame instruction elimination so it will not mess
  // with stack arguments.
  TFI->spillFPBP(MF);

  // Calculate the MaxCallFrameSize value for the function's frame
  // information. Also eliminates call frame pseudo instructions.
  calculateCallFrameInfo(MF);

  // Determine placement of CSR spill/restore code and prolog/epilog code:
  // place all spills in the entry block, all restores in return blocks.
  calculateSaveRestoreBlocks(MF);

  // Stash away DBG_VALUEs that should not be moved by insertion of prolog code.
  SavedDbgValuesMap EntryDbgValues;
  for (MachineBasicBlock *SaveBlock : SaveBlocks)
    stashEntryDbgValues(*SaveBlock, EntryDbgValues);

  // Handle CSR spilling and restoring, for targets that need it.
  if (MF.getTarget().usesPhysRegsForValues())
    spillCalleeSavedRegs(MF);

  // Allow the target machine to make final modifications to the function
  // before the frame layout is finalized.
  TFI->processFunctionBeforeFrameFinalized(MF, RS);

  // Calculate actual frame offsets for all abstract stack objects...
  calculateFrameObjectOffsets(MF);

  // Report a request no target could honor, before asking about target support.
  // A request the target cannot discharge is instead reported by
  // planClearStack/planClearRegisters, from within insertClearingSequences
  // below; that only runs for a function that reaches insertPrologEpilogCode,
  // which a naked function never does, so this is the one report a naked
  // function gets even though it still carries the attribute.
  diagnoseIgnoredZeroizeRequestsOnNakedFunction(MF);

  // Add prolog and epilog code to the function.  This function is required
  // to align the stack frame as necessary for any stack variables or
  // called functions.  Because of this, calculateCalleeSavedRegisters()
  // must be called before this function in order to set the AdjustsStack
  // and MaxCallFrameSize variables.
  if (!F.hasFnAttribute(Attribute::Naked))
    insertPrologEpilogCode(MF);

  // Reinsert stashed debug values at the start of the entry blocks.
  for (auto &I : EntryDbgValues)
    I.first->insert(I.first->begin(), I.second.begin(), I.second.end());

  // Allow the target machine to make final modifications to the function
  // before the frame layout is finalized.
  TFI->processFunctionBeforeFrameIndicesReplaced(MF, RS);

  // Replace all MO_FrameIndex operands with physical register references
  // and actual offsets.
  if (TFI->needsFrameIndexResolution(MF)) {
    // Allow the target to determine this after knowing the frame size.
    FrameIndexEliminationScavenging =
        (RS && !FrameIndexVirtualScavenging) ||
        TRI->requiresFrameIndexReplacementScavenging(MF);

    if (TRI->eliminateFrameIndicesBackwards())
      replaceFrameIndicesBackward(MF);
    else
      replaceFrameIndices(MF);
  }

  // If register scavenging is needed, as we've enabled doing it as a
  // post-pass, scavenge the virtual registers that frame index elimination
  // inserted.
  if (TRI->requiresRegisterScavenging(MF) && FrameIndexVirtualScavenging)
    scavengeFrameVirtualRegs(MF, *RS);

  // Warn on stack size when we exceeds the given limit.
  MachineFrameInfo &MFI = MF.getFrameInfo();
  uint64_t StackSize = MFI.getStackSize();

  uint64_t Threshold = TFI->getStackThreshold();
  if (MF.getFunction().hasFnAttribute("warn-stack-size")) {
    bool Failed = MF.getFunction()
                      .getFnAttribute("warn-stack-size")
                      .getValueAsString()
                      .getAsInteger(10, Threshold);
    // Verifier should have caught this.
    assert(!Failed && "Invalid warn-stack-size fn attr value");
    (void)Failed;
  }
  uint64_t UnsafeStackSize = MFI.getUnsafeStackSize();
  if (MF.getFunction().hasFnAttribute(Attribute::SafeStack))
    StackSize += UnsafeStackSize;

  if (StackSize > Threshold) {
    DiagnosticInfoStackSize DiagStackSize(F, StackSize, Threshold, DS_Warning);
    F.getContext().diagnose(DiagStackSize);
    int64_t SpillSize = 0;
    for (int Idx = MFI.getObjectIndexBegin(), End = MFI.getObjectIndexEnd();
         Idx != End; ++Idx) {
      if (MFI.isSpillSlotObjectIndex(Idx))
        SpillSize += MFI.getObjectSize(Idx);
    }

    [[maybe_unused]] float SpillPct =
        static_cast<float>(SpillSize) / static_cast<float>(StackSize);
    LLVM_DEBUG(
        dbgs() << formatv("{0}/{1} ({3:P}) spills, {2}/{1} ({4:P}) variables",
                          SpillSize, StackSize, StackSize - SpillSize, SpillPct,
                          1.0f - SpillPct));
    if (UnsafeStackSize != 0) {
      LLVM_DEBUG(dbgs() << formatv(", {0}/{2} ({1:P}) unsafe stack",
                                   UnsafeStackSize,
                                   static_cast<float>(UnsafeStackSize) /
                                       static_cast<float>(StackSize),
                                   StackSize));
    }
    LLVM_DEBUG(dbgs() << "\n");
  }

  ORE->emit([&]() {
    return MachineOptimizationRemarkAnalysis(DEBUG_TYPE, "StackSize",
                                             MF.getFunction().getSubprogram(),
                                             &MF.front())
           << ore::NV("NumStackBytes", StackSize)
           << " stack bytes in function '"
           << ore::NV("Function", MF.getFunction().getName()) << "'";
  });

  // Emit any remarks implemented for the target, based on final frame layout.
  TFI->emitRemarks(MF, ORE);

  delete RS;
  SaveBlocks.clear();
  RestoreBlocks.clear();
  MFI.clearSavePoints();
  MFI.clearRestorePoints();
  return true;
}

/// runOnMachineFunction - Insert prolog/epilog code and replace abstract
/// frame indexes with appropriate references.
bool PEILegacy::runOnMachineFunction(MachineFunction &MF) {
  MachineOptimizationRemarkEmitter *ORE =
      &getAnalysis<MachineOptimizationRemarkEmitterPass>().getORE();
  return PEIImpl(ORE).run(MF);
}

PreservedAnalyses
PrologEpilogInserterPass::run(MachineFunction &MF,
                              MachineFunctionAnalysisManager &MFAM) {
  MachineOptimizationRemarkEmitter &ORE =
      MFAM.getResult<MachineOptimizationRemarkEmitterAnalysis>(MF);
  if (!PEIImpl(&ORE).run(MF))
    return PreservedAnalyses::all();

  return getMachineFunctionPassPreservedAnalyses();
}

/// Calculate the MaxCallFrameSize variable for the function's frame
/// information and eliminate call frame pseudo instructions.
void PEIImpl::calculateCallFrameInfo(MachineFunction &MF) {
  const TargetInstrInfo &TII = *MF.getSubtarget().getInstrInfo();
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();
  MachineFrameInfo &MFI = MF.getFrameInfo();

  // Get the function call frame set-up and tear-down instruction opcode
  unsigned FrameSetupOpcode = TII.getCallFrameSetupOpcode();
  unsigned FrameDestroyOpcode = TII.getCallFrameDestroyOpcode();

  // Early exit for targets which have no call frame setup/destroy pseudo
  // instructions.
  if (FrameSetupOpcode == ~0u && FrameDestroyOpcode == ~0u)
    return;

  // (Re-)Compute the MaxCallFrameSize.
  [[maybe_unused]] uint64_t MaxCFSIn =
      MFI.isMaxCallFrameSizeComputed() ? MFI.getMaxCallFrameSize() : UINT64_MAX;
  std::vector<MachineBasicBlock::iterator> FrameSDOps;
  MFI.computeMaxCallFrameSize(MF, &FrameSDOps);
  assert(MFI.getMaxCallFrameSize() <= MaxCFSIn &&
         "Recomputing MaxCFS gave a larger value.");
  assert((FrameSDOps.empty() || MF.getFrameInfo().adjustsStack()) &&
         "AdjustsStack not set in presence of a frame pseudo instruction.");

  if (TFI->canSimplifyCallFramePseudos(MF)) {
    // If call frames are not being included as part of the stack frame, and
    // the target doesn't indicate otherwise, remove the call frame pseudos
    // here. The sub/add sp instruction pairs are still inserted, but we don't
    // need to track the SP adjustment for frame index elimination.
    for (MachineBasicBlock::iterator I : FrameSDOps)
      TFI->eliminateCallFramePseudoInstr(MF, *I->getParent(), I);

    // We can't track the call frame size after call frame pseudos have been
    // eliminated. Set it to zero everywhere to keep MachineVerifier happy.
    for (MachineBasicBlock &MBB : MF)
      MBB.setCallFrameSize(0);
  }
}

/// Compute the sets of entry and return blocks for saving and restoring
/// callee-saved registers, and placing prolog and epilog code.
void PEIImpl::calculateSaveRestoreBlocks(MachineFunction &MF) {
  const MachineFrameInfo &MFI = MF.getFrameInfo();
  // Even when we do not change any CSR, we still want to insert the
  // prologue and epilogue of the function.
  // So set the save points for those.

  // Use the points found by shrink-wrapping, if any.
  if (!MFI.getSavePoints().empty()) {
    assert(MFI.getSavePoints().size() == 1 &&
           "Multiple save points are not yet supported!");
    const auto &SavePoint = *MFI.getSavePoints().begin();
    SaveBlocks.push_back(SavePoint.first);
    assert(MFI.getRestorePoints().size() == 1 &&
           "Multiple restore points are not yet supported!");
    const auto &RestorePoint = *MFI.getRestorePoints().begin();
    MachineBasicBlock *RestoreBlock = RestorePoint.first;
    // If RestoreBlock does not have any successor and is not a return block
    // then the end point is unreachable and we do not need to insert any
    // epilogue.
    if (!RestoreBlock->succ_empty() || RestoreBlock->isReturnBlock())
      RestoreBlocks.push_back(RestoreBlock);
    return;
  }

  // Save refs to entry and return blocks.
  SaveBlocks.push_back(&MF.front());
  for (MachineBasicBlock &MBB : MF) {
    if (MBB.isEHFuncletEntry())
      SaveBlocks.push_back(&MBB);
    if (MBB.isReturnBlock())
      RestoreBlocks.push_back(&MBB);
  }
}

static void assignCalleeSavedSpillSlots(MachineFunction &F,
                                        const BitVector &SavedRegs) {
  if (SavedRegs.empty())
    return;

  const TargetRegisterInfo *RegInfo = F.getSubtarget().getRegisterInfo();
  const MCPhysReg *CSRegs = F.getRegInfo().getCalleeSavedRegs();
  BitVector CSMask(SavedRegs.size());

  for (unsigned i = 0; CSRegs[i]; ++i)
    CSMask.set(CSRegs[i]);

  std::vector<CalleeSavedInfo> CSI;
  for (unsigned i = 0; CSRegs[i]; ++i) {
    unsigned Reg = CSRegs[i];
    if (SavedRegs.test(Reg)) {
      bool SavedSuper = false;
      for (const MCPhysReg &SuperReg : RegInfo->superregs(Reg)) {
        // Some backends set all aliases for some registers as saved, such as
        // Mips's $fp, so they appear in SavedRegs but not CSRegs.
        if (SavedRegs.test(SuperReg) && CSMask.test(SuperReg)) {
          SavedSuper = true;
          break;
        }
      }

      if (!SavedSuper)
        CSI.push_back(CalleeSavedInfo(Reg));
    }
  }

  const TargetFrameLowering *TFI = F.getSubtarget().getFrameLowering();
  MachineFrameInfo &MFI = F.getFrameInfo();
  if (!TFI->assignCalleeSavedSpillSlots(F, RegInfo, CSI)) {
    // If target doesn't implement this, use generic code.

    if (CSI.empty())
      return; // Early exit if no callee saved registers are modified!

    unsigned NumFixedSpillSlots;
    const TargetFrameLowering::SpillSlot *FixedSpillSlots =
        TFI->getCalleeSavedSpillSlots(NumFixedSpillSlots);

    // Now that we know which registers need to be saved and restored, allocate
    // stack slots for them.
    for (auto &CS : CSI) {
      // If the target has spilled this register to another register or already
      // handled it , we don't need to allocate a stack slot.
      if (CS.isSpilledToReg())
        continue;

      MCRegister Reg = CS.getReg();
      const TargetRegisterClass *RC = RegInfo->getMinimalPhysRegClass(Reg);

      int FrameIdx;
      if (RegInfo->hasReservedSpillSlot(F, Reg, FrameIdx)) {
        CS.setFrameIdx(FrameIdx);
        continue;
      }

      // Check to see if this physreg must be spilled to a particular stack slot
      // on this target.
      const TargetFrameLowering::SpillSlot *FixedSlot = FixedSpillSlots;
      while (FixedSlot != FixedSpillSlots + NumFixedSpillSlots &&
             FixedSlot->Reg != Reg)
        ++FixedSlot;

      unsigned Size = RegInfo->getSpillSize(*RC);
      if (FixedSlot == FixedSpillSlots + NumFixedSpillSlots) {
        // Nope, just spill it anywhere convenient.
        Align Alignment = RegInfo->getSpillAlign(*RC);
        // We may not be able to satisfy the desired alignment specification of
        // the TargetRegisterClass if the stack alignment is smaller. Use the
        // min.
        Alignment = std::min(Alignment, TFI->getStackAlign());
        FrameIdx = MFI.CreateStackObject(Size, Alignment, true, nullptr,
                                         RegInfo->getSpillStackID(*RC));
        MFI.setIsCalleeSavedObjectIndex(FrameIdx, true);
      } else {
        // Spill it to the stack where we must.
        FrameIdx = MFI.CreateFixedSpillStackObject(Size, FixedSlot->Offset);
      }

      CS.setFrameIdx(FrameIdx);
    }
  }

  MFI.setCalleeSavedInfo(CSI);
}

/// Helper function to update the liveness information for the callee-saved
/// registers.
static void updateLiveness(MachineFunction &MF) {
  MachineFrameInfo &MFI = MF.getFrameInfo();
  // Visited will contain all the basic blocks that are in the region
  // where the callee saved registers are alive:
  // - Anything that is not Save or Restore -> LiveThrough.
  // - Save -> LiveIn.
  // - Restore -> LiveOut.
  // The live-out is not attached to the block, so no need to keep
  // Restore in this set.
  SmallPtrSet<MachineBasicBlock *, 8> Visited;
  SmallVector<MachineBasicBlock *, 8> WorkList;
  MachineBasicBlock *Entry = &MF.front();

  assert(MFI.getSavePoints().size() < 2 &&
         "Multiple save points not yet supported!");
  MachineBasicBlock *Save = MFI.getSavePoints().empty()
                                ? nullptr
                                : (*MFI.getSavePoints().begin()).first;

  if (!Save)
    Save = Entry;

  if (Entry != Save) {
    WorkList.push_back(Entry);
    Visited.insert(Entry);
  }
  Visited.insert(Save);

  assert(MFI.getRestorePoints().size() < 2 &&
         "Multiple restore points not yet supported!");
  MachineBasicBlock *Restore = MFI.getRestorePoints().empty()
                                   ? nullptr
                                   : (*MFI.getRestorePoints().begin()).first;
  if (Restore)
    // By construction Restore cannot be visited, otherwise it
    // means there exists a path to Restore that does not go
    // through Save.
    WorkList.push_back(Restore);

  while (!WorkList.empty()) {
    const MachineBasicBlock *CurBB = WorkList.pop_back_val();
    // By construction, the region that is after the save point is
    // dominated by the Save and post-dominated by the Restore.
    if (CurBB == Save && Save != Restore)
      continue;
    // Enqueue all the successors not already visited.
    // Those are by construction either before Save or after Restore.
    for (MachineBasicBlock *SuccBB : CurBB->successors())
      if (Visited.insert(SuccBB).second)
        WorkList.push_back(SuccBB);
  }

  const std::vector<CalleeSavedInfo> &CSI = MFI.getCalleeSavedInfo();

  MachineRegisterInfo &MRI = MF.getRegInfo();
  for (const CalleeSavedInfo &I : CSI) {
    for (MachineBasicBlock *MBB : Visited) {
      MCRegister Reg = I.getReg();
      // Add the callee-saved register as live-in.
      // It's killed at the spill.
      if (!MRI.isReserved(Reg) && !MBB->isLiveIn(Reg))
        MBB->addLiveIn(Reg);
    }
    // If callee-saved register is spilled to another register rather than
    // spilling to stack, the destination register has to be marked as live for
    // each MBB between the prologue and epilogue so that it is not clobbered
    // before it is reloaded in the epilogue. The Visited set contains all
    // blocks outside of the region delimited by prologue/epilogue.
    if (I.isSpilledToReg()) {
      for (MachineBasicBlock &MBB : MF) {
        if (Visited.count(&MBB))
          continue;
        MCRegister DstReg = I.getDstReg();
        if (!MBB.isLiveIn(DstReg))
          MBB.addLiveIn(DstReg);
      }
    }
  }
}

/// Insert spill code for the callee-saved registers used in the function.
static void insertCSRSaves(MachineBasicBlock &SaveBlock,
                           ArrayRef<CalleeSavedInfo> CSI) {
  MachineFunction &MF = *SaveBlock.getParent();
  const TargetInstrInfo *TII = MF.getSubtarget().getInstrInfo();
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();
  const TargetRegisterInfo *TRI = MF.getSubtarget().getRegisterInfo();

  MachineBasicBlock::iterator I = SaveBlock.begin();
  if (!TFI->spillCalleeSavedRegisters(SaveBlock, I, CSI, TRI)) {
    for (const CalleeSavedInfo &CS : CSI) {
      TFI->spillCalleeSavedRegister(SaveBlock, I, CS, TII, TRI);
    }
  }
}

/// Insert restore code for the callee-saved registers used in the function.
static void insertCSRRestores(MachineBasicBlock &RestoreBlock,
                              std::vector<CalleeSavedInfo> &CSI) {
  MachineFunction &MF = *RestoreBlock.getParent();
  const TargetInstrInfo *TII = MF.getSubtarget().getInstrInfo();
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();
  const TargetRegisterInfo *TRI = MF.getSubtarget().getRegisterInfo();

  // Restore all registers immediately before the return and any
  // terminators that precede it.
  MachineBasicBlock::iterator I = RestoreBlock.getFirstTerminator();

  if (!TFI->restoreCalleeSavedRegisters(RestoreBlock, I, CSI, TRI)) {
    for (const CalleeSavedInfo &CI : reverse(CSI)) {
      TFI->restoreCalleeSavedRegister(RestoreBlock, I, CI, TII, TRI);
    }
  }
}

void PEIImpl::spillCalleeSavedRegs(MachineFunction &MF) {
  // We can't list this requirement in getRequiredProperties because some
  // targets (WebAssembly) use virtual registers past this point, and the pass
  // pipeline is set up without giving the passes a chance to look at the
  // TargetMachine.
  // FIXME: Find a way to express this in getRequiredProperties.
  assert(MF.getProperties().hasNoVRegs());

  const Function &F = MF.getFunction();
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();
  MachineFrameInfo &MFI = MF.getFrameInfo();

  // Determine which of the registers in the callee save list should be saved.
  BitVector SavedRegs;
  TFI->determineCalleeSaves(MF, SavedRegs, RS);

  // Assign stack slots for any callee-saved registers that must be spilled.
  assignCalleeSavedSpillSlots(MF, SavedRegs);

  // Add the code to save and restore the callee saved registers.
  if (!F.hasFnAttribute(Attribute::Naked)) {
    MFI.setCalleeSavedInfoValid(true);

    std::vector<CalleeSavedInfo> &CSI = MFI.getCalleeSavedInfo();

    // Fill SavePoints and RestorePoints with CalleeSavedRegisters
    if (!MFI.getSavePoints().empty()) {
      SaveRestorePoints SaveRestorePts;
      for (const auto &SavePoint : MFI.getSavePoints())
        SaveRestorePts.insert({SavePoint.first, CSI});
      MFI.setSavePoints(std::move(SaveRestorePts));

      SaveRestorePts.clear();
      for (const auto &RestorePoint : MFI.getRestorePoints())
        SaveRestorePts.insert({RestorePoint.first, CSI});
      MFI.setRestorePoints(std::move(SaveRestorePts));
    }

    if (!CSI.empty()) {
      if (!MFI.hasCalls())
        NumLeafFuncWithSpills++;

      for (MachineBasicBlock *SaveBlock : SaveBlocks)
        insertCSRSaves(*SaveBlock, CSI);

      // Update the live-in information of all the blocks up to the save point.
      updateLiveness(MF);

      for (MachineBasicBlock *RestoreBlock : RestoreBlocks)
        insertCSRRestores(*RestoreBlock, CSI);
    }
  }
}

/// AdjustStackOffset - Helper function used to adjust the stack frame offset.
static inline void AdjustStackOffset(MachineFrameInfo &MFI, int FrameIdx,
                                     bool StackGrowsDown, int64_t &Offset,
                                     Align &MaxAlign) {
  // If the stack grows down, add the object size to find the lowest address.
  if (StackGrowsDown)
    Offset += MFI.getObjectSize(FrameIdx);

  Align Alignment = MFI.getObjectAlign(FrameIdx);

  // If the alignment of this object is greater than that of the stack, then
  // increase the stack alignment to match.
  MaxAlign = std::max(MaxAlign, Alignment);

  // Adjust to alignment boundary.
  Offset = alignTo(Offset, Alignment);

  if (StackGrowsDown) {
    LLVM_DEBUG(dbgs() << "alloc FI(" << FrameIdx << ") at SP[" << -Offset
                      << "]\n");
    MFI.setObjectOffset(FrameIdx, -Offset); // Set the computed offset
  } else {
    LLVM_DEBUG(dbgs() << "alloc FI(" << FrameIdx << ") at SP[" << Offset
                      << "]\n");
    MFI.setObjectOffset(FrameIdx, Offset);
    Offset += MFI.getObjectSize(FrameIdx);
  }
}

/// Compute which bytes of fixed and callee-save stack area are unused and keep
/// track of them in StackBytesFree.
static inline void computeFreeStackSlots(MachineFrameInfo &MFI,
                                         bool StackGrowsDown,
                                         int64_t FixedCSEnd,
                                         BitVector &StackBytesFree) {
  // Avoid undefined int64_t -> int conversion below in extreme case.
  if (FixedCSEnd > std::numeric_limits<int>::max())
    return;

  StackBytesFree.resize(FixedCSEnd, true);

  SmallVector<int, 16> AllocatedFrameSlots;
  // Add fixed objects.
  for (int i = MFI.getObjectIndexBegin(); i != 0; ++i)
    // StackSlot scavenging is only implemented for the default stack.
    if (MFI.getStackID(i) == TargetStackID::Default)
      AllocatedFrameSlots.push_back(i);
  // Add callee-save objects if there are any.
  for (int i = MFI.getObjectIndexBegin(); i < MFI.getObjectIndexEnd(); i++)
    if (MFI.isCalleeSavedObjectIndex(i) &&
        MFI.getStackID(i) == TargetStackID::Default)
      AllocatedFrameSlots.push_back(i);

  for (int i : AllocatedFrameSlots) {
    // These are converted from int64_t, but they should always fit in int
    // because of the FixedCSEnd check above.
    int ObjOffset = MFI.getObjectOffset(i);
    int ObjSize = MFI.getObjectSize(i);
    int ObjStart, ObjEnd;
    if (StackGrowsDown) {
      // ObjOffset is negative when StackGrowsDown is true.
      ObjStart = -ObjOffset - ObjSize;
      ObjEnd = -ObjOffset;
    } else {
      ObjStart = ObjOffset;
      ObjEnd = ObjOffset + ObjSize;
    }
    // Ignore fixed holes that are in the previous stack frame.
    if (ObjEnd > 0)
      StackBytesFree.reset(ObjStart, ObjEnd);
  }
}

/// Assign frame object to an unused portion of the stack in the fixed stack
/// object range.  Return true if the allocation was successful.
static inline bool scavengeStackSlot(MachineFrameInfo &MFI, int FrameIdx,
                                     bool StackGrowsDown, Align MaxAlign,
                                     BitVector &StackBytesFree) {
  if (MFI.isVariableSizedObjectIndex(FrameIdx))
    return false;

  if (StackBytesFree.none()) {
    // clear it to speed up later scavengeStackSlot calls to
    // StackBytesFree.none()
    StackBytesFree.clear();
    return false;
  }

  Align ObjAlign = MFI.getObjectAlign(FrameIdx);
  if (ObjAlign > MaxAlign)
    return false;

  int64_t ObjSize = MFI.getObjectSize(FrameIdx);
  int FreeStart;
  for (FreeStart = StackBytesFree.find_first(); FreeStart != -1;
       FreeStart = StackBytesFree.find_next(FreeStart)) {

    // Check that free space has suitable alignment.
    unsigned ObjStart = StackGrowsDown ? FreeStart + ObjSize : FreeStart;
    if (alignTo(ObjStart, ObjAlign) != ObjStart)
      continue;

    if (FreeStart + ObjSize > StackBytesFree.size())
      return false;

    bool AllBytesFree = true;
    for (unsigned Byte = 0; Byte < ObjSize; ++Byte)
      if (!StackBytesFree.test(FreeStart + Byte)) {
        AllBytesFree = false;
        break;
      }
    if (AllBytesFree)
      break;
  }

  if (FreeStart == -1)
    return false;

  if (StackGrowsDown) {
    int ObjStart = -(FreeStart + ObjSize);
    LLVM_DEBUG(dbgs() << "alloc FI(" << FrameIdx << ") scavenged at SP["
                      << ObjStart << "]\n");
    MFI.setObjectOffset(FrameIdx, ObjStart);
  } else {
    LLVM_DEBUG(dbgs() << "alloc FI(" << FrameIdx << ") scavenged at SP["
                      << FreeStart << "]\n");
    MFI.setObjectOffset(FrameIdx, FreeStart);
  }

  StackBytesFree.reset(FreeStart, FreeStart + ObjSize);
  return true;
}

/// AssignProtectedObjSet - Helper function to assign large stack objects (i.e.,
/// those required to be close to the Stack Protector) to stack offsets.
static void AssignProtectedObjSet(const StackObjSet &UnassignedObjs,
                                  SmallSet<int, 16> &ProtectedObjs,
                                  MachineFrameInfo &MFI, bool StackGrowsDown,
                                  int64_t &Offset, Align &MaxAlign) {

  for (int i : UnassignedObjs) {
    AdjustStackOffset(MFI, i, StackGrowsDown, Offset, MaxAlign);
    ProtectedObjs.insert(i);
  }
}

/// calculateFrameObjectOffsets - Calculate actual frame offsets for all of the
/// abstract stack objects.
void PEIImpl::calculateFrameObjectOffsets(MachineFunction &MF) {
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  bool StackGrowsDown =
    TFI.getStackGrowthDirection() == TargetFrameLowering::StackGrowsDown;

  // Loop over all of the stack objects, assigning sequential addresses...
  MachineFrameInfo &MFI = MF.getFrameInfo();

  // Start at the beginning of the local area.
  // The Offset is the distance from the stack top in the direction
  // of stack growth -- so it's always nonnegative.
  int LocalAreaOffset = TFI.getOffsetOfLocalArea();
  if (StackGrowsDown)
    LocalAreaOffset = -LocalAreaOffset;
  assert(LocalAreaOffset >= 0
         && "Local area offset should be in direction of stack growth");
  int64_t Offset = LocalAreaOffset;

#ifdef EXPENSIVE_CHECKS
  for (unsigned i = 0, e = MFI.getObjectIndexEnd(); i != e; ++i)
    if (!MFI.isDeadObjectIndex(i) &&
        MFI.getStackID(i) == TargetStackID::Default)
      assert(MFI.getObjectAlign(i) <= MFI.getMaxAlign() &&
             "MaxAlignment is invalid");
#endif

  // If there are fixed sized objects that are preallocated in the local area,
  // non-fixed objects can't be allocated right at the start of local area.
  // Adjust 'Offset' to point to the end of last fixed sized preallocated
  // object.
  for (int i = MFI.getObjectIndexBegin(); i != 0; ++i) {
    // Only allocate objects on the default stack.
    if (MFI.getStackID(i) != TargetStackID::Default)
      continue;

    int64_t FixedOff;
    if (StackGrowsDown) {
      // The maximum distance from the stack pointer is at lower address of
      // the object -- which is given by offset. For down growing stack
      // the offset is negative, so we negate the offset to get the distance.
      FixedOff = -MFI.getObjectOffset(i);
    } else {
      // The maximum distance from the start pointer is at the upper
      // address of the object.
      FixedOff = MFI.getObjectOffset(i) + MFI.getObjectSize(i);
    }
    if (FixedOff > Offset) Offset = FixedOff;
  }

  Align MaxAlign = MFI.getMaxAlign();
  // First assign frame offsets to stack objects that are used to spill
  // callee saved registers.
  auto AllFIs = seq(MFI.getObjectIndexBegin(), MFI.getObjectIndexEnd());
  for (int FI : reverse_conditionally(AllFIs, /*Reverse=*/!StackGrowsDown)) {
    // Only allocate objects on the default stack.
    if (!MFI.isCalleeSavedObjectIndex(FI) ||
        MFI.getStackID(FI) != TargetStackID::Default)
      continue;

    // TODO: should this just be if (MFI.isDeadObjectIndex(FI))
    if (!StackGrowsDown && MFI.isDeadObjectIndex(FI))
      continue;

    AdjustStackOffset(MFI, FI, StackGrowsDown, Offset, MaxAlign);
  }

  assert(MaxAlign == MFI.getMaxAlign() &&
         "MFI.getMaxAlign should already account for all callee-saved "
         "registers without a fixed stack slot");

  // FixedCSEnd is the stack offset to the end of the fixed and callee-save
  // stack area.
  int64_t FixedCSEnd = Offset;

  // Make sure the special register scavenging spill slot is closest to the
  // incoming stack pointer if a frame pointer is required and is closer
  // to the incoming rather than the final stack pointer.
  const TargetRegisterInfo *RegInfo = MF.getSubtarget().getRegisterInfo();
  bool EarlyScavengingSlots = TFI.allocateScavengingFrameIndexesNearIncomingSP(MF);
  if (RS && EarlyScavengingSlots) {
    SmallVector<int, 2> SFIs;
    RS->getScavengingFrameIndices(SFIs);
    for (int SFI : SFIs)
      AdjustStackOffset(MFI, SFI, StackGrowsDown, Offset, MaxAlign);
  }

  // FIXME: Once this is working, then enable flag will change to a target
  // check for whether the frame is large enough to want to use virtual
  // frame index registers. Functions which don't want/need this optimization
  // will continue to use the existing code path.
  if (MFI.getUseLocalStackAllocationBlock()) {
    Align Alignment = MFI.getLocalFrameMaxAlign();

    // Adjust to alignment boundary.
    Offset = alignTo(Offset, Alignment);

    LLVM_DEBUG(dbgs() << "Local frame base offset: " << Offset << "\n");

    // Resolve offsets for objects in the local block.
    for (unsigned i = 0, e = MFI.getLocalFrameObjectCount(); i != e; ++i) {
      std::pair<int, int64_t> Entry = MFI.getLocalFrameObjectMap(i);
      int64_t FIOffset = (StackGrowsDown ? -Offset : Offset) + Entry.second;
      LLVM_DEBUG(dbgs() << "alloc FI(" << Entry.first << ") at SP[" << FIOffset
                        << "]\n");
      MFI.setObjectOffset(Entry.first, FIOffset);
    }
    // Allocate the local block
    Offset += MFI.getLocalFrameSize();

    MaxAlign = std::max(Alignment, MaxAlign);
  }

  // Retrieve the Exception Handler registration node.
  int EHRegNodeFrameIndex = std::numeric_limits<int>::max();
  if (const WinEHFuncInfo *FuncInfo = MF.getWinEHFuncInfo())
    EHRegNodeFrameIndex = FuncInfo->EHRegNodeFrameIndex;

  // Make sure that the stack protector comes before the local variables on the
  // stack.
  SmallSet<int, 16> ProtectedObjs;
  if (MFI.hasStackProtectorIndex()) {
    int StackProtectorFI = MFI.getStackProtectorIndex();
    StackObjSet LargeArrayObjs;
    StackObjSet SmallArrayObjs;
    StackObjSet AddrOfObjs;

    // If we need a stack protector, we need to make sure that
    // LocalStackSlotPass didn't already allocate a slot for it.
    // If we are told to use the LocalStackAllocationBlock, the stack protector
    // is expected to be already pre-allocated.
    if (MFI.getStackID(StackProtectorFI) != TargetStackID::Default) {
      // If the stack protector isn't on the default stack then it's up to the
      // target to set the stack offset.
      assert(MFI.getObjectOffset(StackProtectorFI) != 0 &&
             "Offset of stack protector on non-default stack expected to be "
             "already set.");
      assert(!MFI.isObjectPreAllocated(MFI.getStackProtectorIndex()) &&
             "Stack protector on non-default stack expected to not be "
             "pre-allocated by LocalStackSlotPass.");
    } else if (!MFI.getUseLocalStackAllocationBlock()) {
      AdjustStackOffset(MFI, StackProtectorFI, StackGrowsDown, Offset,
                        MaxAlign);
    } else if (!MFI.isObjectPreAllocated(MFI.getStackProtectorIndex())) {
      llvm_unreachable(
          "Stack protector not pre-allocated by LocalStackSlotPass.");
    }

    // Assign large stack objects first.
    for (unsigned i = 0, e = MFI.getObjectIndexEnd(); i != e; ++i) {
      if (MFI.isObjectPreAllocated(i) && MFI.getUseLocalStackAllocationBlock())
        continue;
      if (MFI.isCalleeSavedObjectIndex(i))
        continue;
      if (RS && RS->isScavengingFrameIndex((int)i))
        continue;
      if (MFI.isDeadObjectIndex(i))
        continue;
      if (StackProtectorFI == (int)i || EHRegNodeFrameIndex == (int)i)
        continue;
      // Only allocate objects on the default stack.
      if (MFI.getStackID(i) != TargetStackID::Default)
        continue;

      switch (MFI.getObjectSSPLayout(i)) {
      case MachineFrameInfo::SSPLK_None:
        continue;
      case MachineFrameInfo::SSPLK_SmallArray:
        SmallArrayObjs.insert(i);
        continue;
      case MachineFrameInfo::SSPLK_AddrOf:
        AddrOfObjs.insert(i);
        continue;
      case MachineFrameInfo::SSPLK_LargeArray:
        LargeArrayObjs.insert(i);
        continue;
      }
      llvm_unreachable("Unexpected SSPLayoutKind.");
    }

    // We expect **all** the protected stack objects to be pre-allocated by
    // LocalStackSlotPass. If it turns out that PEI still has to allocate some
    // of them, we may end up messing up the expected order of the objects.
    if (MFI.getUseLocalStackAllocationBlock() &&
        !(LargeArrayObjs.empty() && SmallArrayObjs.empty() &&
          AddrOfObjs.empty()))
      llvm_unreachable("Found protected stack objects not pre-allocated by "
                       "LocalStackSlotPass.");

    AssignProtectedObjSet(LargeArrayObjs, ProtectedObjs, MFI, StackGrowsDown,
                          Offset, MaxAlign);
    AssignProtectedObjSet(SmallArrayObjs, ProtectedObjs, MFI, StackGrowsDown,
                          Offset, MaxAlign);
    AssignProtectedObjSet(AddrOfObjs, ProtectedObjs, MFI, StackGrowsDown,
                          Offset, MaxAlign);
  }

  SmallVector<int, 8> ObjectsToAllocate;

  // Then prepare to assign frame offsets to stack objects that are not used to
  // spill callee saved registers.
  for (unsigned i = 0, e = MFI.getObjectIndexEnd(); i != e; ++i) {
    if (MFI.isObjectPreAllocated(i) && MFI.getUseLocalStackAllocationBlock())
      continue;
    if (MFI.isCalleeSavedObjectIndex(i))
      continue;
    if (RS && RS->isScavengingFrameIndex((int)i))
      continue;
    if (MFI.isDeadObjectIndex(i))
      continue;
    if (MFI.getStackProtectorIndex() == (int)i || EHRegNodeFrameIndex == (int)i)
      continue;
    if (ProtectedObjs.count(i))
      continue;
    // Only allocate objects on the default stack.
    if (MFI.getStackID(i) != TargetStackID::Default)
      continue;

    // Add the objects that we need to allocate to our working set.
    ObjectsToAllocate.push_back(i);
  }

  // Allocate the EH registration node first if one is present.
  if (EHRegNodeFrameIndex != std::numeric_limits<int>::max())
    AdjustStackOffset(MFI, EHRegNodeFrameIndex, StackGrowsDown, Offset,
                      MaxAlign);

  // Give the targets a chance to order the objects the way they like it.
  if (MF.getTarget().getOptLevel() != CodeGenOptLevel::None &&
      MF.getTarget().Options.StackSymbolOrdering)
    TFI.orderFrameObjects(MF, ObjectsToAllocate);

  // Keep track of which bytes in the fixed and callee-save range are used so we
  // can use the holes when allocating later stack objects.  Only do this if
  // stack protector isn't being used and the target requests it and we're
  // optimizing.
  BitVector StackBytesFree;
  if (!ObjectsToAllocate.empty() &&
      MF.getTarget().getOptLevel() != CodeGenOptLevel::None &&
      MFI.getStackProtectorIndex() < 0 && TFI.enableStackSlotScavenging(MF))
    computeFreeStackSlots(MFI, StackGrowsDown, FixedCSEnd, StackBytesFree);

  // Now walk the objects and actually assign base offsets to them.
  for (auto &Object : ObjectsToAllocate)
    if (!scavengeStackSlot(MFI, Object, StackGrowsDown, MaxAlign,
                           StackBytesFree))
      AdjustStackOffset(MFI, Object, StackGrowsDown, Offset, MaxAlign);

  // Make sure the special register scavenging spill slot is closest to the
  // stack pointer.
  if (RS && !EarlyScavengingSlots) {
    SmallVector<int, 2> SFIs;
    RS->getScavengingFrameIndices(SFIs);
    for (int SFI : SFIs)
      AdjustStackOffset(MFI, SFI, StackGrowsDown, Offset, MaxAlign);
  }

  if (!TFI.targetHandlesStackFrameRounding()) {
    // If we have reserved argument space for call sites in the function
    // immediately on entry to the current function, count it as part of the
    // overall stack size.
    if (MFI.adjustsStack() && TFI.hasReservedCallFrame(MF))
      Offset += MFI.getMaxCallFrameSize();

    // Round up the size to a multiple of the alignment.  If the function has
    // any calls or alloca's, align to the target's StackAlignment value to
    // ensure that the callee's frame or the alloca data is suitably aligned;
    // otherwise, for leaf functions, align to the TransientStackAlignment
    // value.
    Align StackAlign;
    if (MFI.adjustsStack() || MFI.hasVarSizedObjects() ||
        (RegInfo->hasStackRealignment(MF) && MFI.getObjectIndexEnd() != 0))
      StackAlign = TFI.getStackAlign();
    else
      StackAlign = TFI.getTransientStackAlign();

    // If the frame pointer is eliminated, all frame offsets will be relative to
    // SP not FP. Align to MaxAlign so this works.
    StackAlign = std::max(StackAlign, MaxAlign);
    int64_t OffsetBeforeAlignment = Offset;
    Offset = alignTo(Offset, StackAlign);

    // If we have increased the offset to fulfill the alignment constrants,
    // then the scavenging spill slots may become harder to reach from the
    // stack pointer, float them so they stay close.
    if (StackGrowsDown && OffsetBeforeAlignment != Offset && RS &&
        !EarlyScavengingSlots) {
      SmallVector<int, 2> SFIs;
      RS->getScavengingFrameIndices(SFIs);
      LLVM_DEBUG(if (!SFIs.empty()) llvm::dbgs()
                     << "Adjusting emergency spill slots!\n";);
      int64_t Delta = Offset - OffsetBeforeAlignment;
      for (int SFI : SFIs) {
        LLVM_DEBUG(llvm::dbgs()
                       << "Adjusting offset of emergency spill slot #" << SFI
                       << " from " << MFI.getObjectOffset(SFI););
        MFI.setObjectOffset(SFI, MFI.getObjectOffset(SFI) - Delta);
        LLVM_DEBUG(llvm::dbgs() << " to " << MFI.getObjectOffset(SFI) << "\n";);
      }
    }
  }

  // Update frame info to pretend that this is part of the stack...
  int64_t StackSize = Offset - LocalAreaOffset;
  MFI.setStackSize(StackSize);
  NumBytesStackSpace += StackSize;
}

/// insertPrologEpilogCode - Scan the function for modified callee saved
/// registers, insert spill code for these callee saved registers, then add
/// prolog and epilog code to the function.
void PEIImpl::insertPrologEpilogCode(MachineFunction &MF) {
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  // Add prologue to the function...
  for (MachineBasicBlock *SaveBlock : SaveBlocks)
    TFI.emitPrologue(MF, *SaveBlock);

  // Add epilogue to restore the callee-save registers in each exiting block.
  for (MachineBasicBlock *RestoreBlock : RestoreBlocks)
    TFI.emitEpilogue(MF, *RestoreBlock);

  // This is the point at which clearing is enforced: registers are allocated,
  // the frame is laid out, and frame indices have not been eliminated yet. Run
  // the clearing sequence at every exit that is in scope.
  insertClearingSequences(MF);

  for (MachineBasicBlock *SaveBlock : SaveBlocks)
    TFI.inlineStackProbe(MF, *SaveBlock);

  // Emit additional code that is required to support segmented stacks, if
  // we've been asked for it.  This, when linked with a runtime with support
  // for segmented stacks (libgcc is one), will result in allocating stack
  // space in small chunks instead of one large contiguous block.
  if (MF.shouldSplitStack()) {
    for (MachineBasicBlock *SaveBlock : SaveBlocks)
      TFI.adjustForSegmentedStacks(MF, *SaveBlock);
  }

  // Emit additional code that is required to explicitly handle the stack in
  // HiPE native code (if needed) when loaded in the Erlang/OTP runtime. The
  // approach is rather similar to that of Segmented Stacks, but it uses a
  // different conditional check and another BIF for allocating more stack
  // space.
  if (MF.getFunction().getCallingConv() == CallingConv::HiPE)
    for (MachineBasicBlock *SaveBlock : SaveBlocks)
      TFI.adjustForHiPEPrologue(MF, *SaveBlock);
}

/// The name of the callee of \p MI, for a call to a known symbol, or the empty
/// string for an indirect call.
static StringRef getCalleeName(const MachineInstr &MI) {
  for (const MachineOperand &MO : MI.operands()) {
    if (MO.isGlobal())
      return MO.getGlobal()->getName();
    if (MO.isSymbol())
      return MO.getSymbolName();
  }
  return StringRef();
}

/// Whether \p MI calls the routine that resumes unwinding after a cleanup.
///
/// The name is the one the target would use to create the call, rather than a
/// hard-coded string: DwarfEHPrepare lowers a resume through these same two
/// libcalls, so asking for them back is what makes the two agree on targets
/// that do not use _Unwind_Resume.
static bool isUnwindResumeCall(const MachineInstr &MI) {
  const MachineFunction *MF = MI.getMF();
  if (!MF)
    return false;

  const TargetLowering *TLI = MF->getSubtarget().getTargetLowering();
  if (!TLI)
    return false;

  StringRef Callee = getCalleeName(MI);
  if (Callee.empty())
    return false;

  for (RTLIB::Libcall LC : {RTLIB::UNWIND_RESUME, RTLIB::CXA_END_CLEANUP})
    if (const char *Name = TLI->getLibcallName(LC))
      if (Callee == Name)
        return true;

  return false;
}

/// The instruction control leaves \p MBB through, if a clearing sequence can be
/// placed at it, or null if it cannot. Only what the exit does with the frame
/// decides this.
///
/// Supported ordinary return edges have been separated before frame lowering.
/// A remaining block with a successor continues in the function. isReturn alone
/// is not enough: catchret carries it but only leaves the exception scope,
/// resuming the function at the block it names, so its registers are still the
/// function's and clearing belongs at the real exit downstream. Clearing at it
/// would also destroy the resumption address the funclet ABI returns.
///
/// Plain returns, tail calls and cleanupret-to-caller carry isReturn. Find the
/// return even when target unwind directives follow it. Landing pads can also
/// resume unwinding through a call instead of a return.
///
/// Non-returning calls, non-local jumps that reload another frame's pointers,
/// and traps are out of scope. A fallback trap or call must not hide an earlier
/// opaque asm exit. In a block without successors, treat an unclassified
/// control transfer as an exit; skip instructions that cannot transfer control.
/// Return null if no in-scope exit is found.
///
/// An inline asm with an empty template emits no instruction and so cannot
/// leave the function. \p SkipEmptyAsm looks past it for the exit; the default
/// keeps it as the position of the sequence.
static MachineInstr *getEnforceableExit(MachineBasicBlock &MBB,
                                        bool SkipEmptyAsm = false) {
  // Ordinary returns have their own blocks. Catchret still has a successor.
  if (!MBB.succ_empty())
    return nullptr;

  // Arm Windows emits SEH_Nop_Ret and SEH_EpilogEnd as terminators after the
  // return. Take the return itself: the uses that keep the clears alive go on
  // the exit instruction, and after a tail call they would read registers its
  // register mask has already clobbered.
  for (MachineInstr &MI : MBB.terminators())
    if (MI.isReturn())
      return &MI;

  // Labels, CFI and the rest of the meta instructions carry no control flow, so
  // the shape of the exit is decided by what is underneath them.
  for (MachineInstr &MI : reverse(MBB.instrs())) {
    if (MI.isMetaInstruction())
      continue;
    // Only a call, a terminator, a branch, a trap or inline asm can transfer
    // control; anything else does not decide the exit. A target may leave
    // such an instruction after the one that does: X86FloatingPoint pops a
    // dead inline asm input after the asm.
    if (!MI.isInlineAsm() && !MI.isCall() && !MI.isTerminator() &&
        !MI.isBranch() && !MI.getDesc().isTrap())
      continue;
    if (SkipEmptyAsm && MI.isInlineAsm() &&
        StringRef(MI.getOperand(InlineAsm::MIOp_AsmString).getSymbolName())
            .empty())
      continue;
    // A trap or noreturn fallback does not rule out an earlier opaque asm
    // exit. Neither fallback itself requires clearing.
    if (MI.isCall()) {
      if (isUnwindResumeCall(MI))
        return &MI;
      continue;
    }
    if (MI.getDesc().isTrap())
      continue;
    // A longjmp is an indirect branch once the jump buffer is reloaded, or a
    // barrier pseudo that expands to one.
    if (MI.isIndirectBranch() ||
        (MI.isTerminator() && MI.isBarrier() && !MI.isBranch()))
      return nullptr;
    // Anything else, inline asm included, may leave the function.
    return &MI;
  }
  return nullptr;
}

/// Whether every exception unwinding into \p Pad's range enters the pad. A
/// cleanup clause does that under any landing-pad personality. A catch-all
/// does under the Itanium C++ personality, which also takes it for foreign
/// exceptions and forced unwinding. A typed catch or a filter lets other
/// exceptions pass the frame.
static bool landsEveryException(const LandingPadInfo &Pad, const Function &F) {
  const BasicBlock *BB = Pad.LandingPadBlock->getBasicBlock();
  const LandingPadInst *LP = BB ? BB->getLandingPadInst() : nullptr;
  if (!LP)
    return false;
  if (LP->isCleanup())
    return true;

  EHPersonality Personality = classifyEHPersonality(F.getPersonalityFn());
  if (Personality != EHPersonality::GNU_CXX &&
      Personality != EHPersonality::GNU_CXX_SjLj)
    return false;
  for (unsigned I = 0, E = LP->getNumClauses(); I != E; ++I)
    if (LP->isCatch(I) && LP->getClause(I)->isNullValue())
      return true;
  return false;
}

static bool hasInlineAsmCleanupEdge(const MachineInstr &MI) {
  const MachineBasicBlock &MBB = *MI.getParent();
  const auto FindEHLabel = [](auto Instructions) -> const MCSymbol * {
    for (const MachineInstr &I : Instructions)
      if (I.isEHLabel())
        return I.getOperand(0).getMCSymbol();
    return nullptr;
  };
  // An EH successor alone could belong to an unrelated invoke in this block.
  const MCSymbol *Begin = FindEHLabel(
      llvm::reverse(make_range(MBB.instr_begin(), MI.getIterator())));
  const MCSymbol *End =
      FindEHLabel(make_range(std::next(MI.getIterator()), MBB.instr_end()));
  if (!Begin || !End)
    return false;

  const MachineFunction &MF = *MI.getMF();
  return llvm::any_of(MF.getLandingPads(), [&](const LandingPadInfo &Pad) {
    if (!Pad.LandingPadBlock)
      return false;
    auto It = llvm::find(Pad.BeginLabels, Begin);
    return It != Pad.BeginLabels.end() &&
           Pad.EndLabels[It - Pad.BeginLabels.begin()] == End &&
           landsEveryException(Pad, MF.getFunction());
  });
}

static StringRef getInlineAsmClearingConflict(const MachineInstr &MI,
                                              Register StackPointer,
                                              const TargetRegisterInfo &TRI) {
  if (StackPointer && MI.modifiesRegister(StackPointer, &TRI))
    return "inline assembly writes the stack pointer";
  unsigned ExtraInfo = MI.getOperand(InlineAsm::MIOp_ExtraInfo).getImm();
  if (!(ExtraInfo & InlineAsm::Extra_MayUnwind) || hasInlineAsmCleanupEdge(MI))
    return {};
  return "unwinding inline assembly has no compiler-visible cleanup edge";
}

static StringRef
getInlineAsmBlockClearingConflict(MachineBasicBlock &MBB, Register StackPointer,
                                  const TargetRegisterInfo &TRI) {
  bool HasInlineAsm = false;
  for (const MachineInstr &MI : MBB.instrs()) {
    if (!MI.isInlineAsm())
      continue;
    HasInlineAsm = true;
    if (StringRef Conflict = getInlineAsmClearingConflict(MI, StackPointer, TRI);
        !Conflict.empty())
      return Conflict;
  }
  if (HasInlineAsm)
    if (const MachineInstr *Exit =
            getEnforceableExit(MBB, /*SkipEmptyAsm=*/true);
        Exit && Exit->isInlineAsm())
      return "inline assembly may leave without a compiler-visible exit";
  return {};
}

static bool validateInlineAsmForClearing(MachineFunction &MF) {
  const Function &F = MF.getFunction();
  if (!F.hasZeroizeStack() && !F.hasFnAttribute("zeroize-flags"))
    return true;

  const auto &STI = MF.getSubtarget();
  const TargetLowering *TLI = STI.getTargetLowering();
  Register StackPointer =
      TLI ? TLI->getStackPointerRegisterToSaveRestore() : Register();
  const TargetRegisterInfo &TRI = *STI.getRegisterInfo();
  for (MachineBasicBlock &MBB : MF) {
    StringRef Conflict = getInlineAsmBlockClearingConflict(MBB, StackPointer, TRI);
    if (Conflict.empty())
      continue;
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F, Twine("cannot enforce function-exit clearing: ") + Conflict});
    return false;
  }
  return true;
}

/// A short stable name for the exit \p ExitMI leaves through, for the print
/// only. The emission does not classify exits; it only needs their position,
/// which getEnforceableExit() gives.
static StringRef getExitKindName(const MachineInstr &ExitMI) {
  if (ExitMI.isEHScopeReturn())
    return "eh-scope-return";
  if (ExitMI.isReturn())
    return ExitMI.isCall() ? "tail-call" : "return";
  if (ExitMI.isCall())
    return "unwind-resume";
  return "unknown";
}

/// Where the clearing sequence goes at \p ExitMI of \p MBB. Every step emits
/// here, so the emit order is the run order. At an exit that leaves through a
/// terminator it goes in front of the first terminator (after the epilogue,
/// where register clearing has always gone). An exit that leaves through a call,
/// one that resumes unwinding, has no terminator, so it goes in front of the
/// call: after it is after the function.
static MachineBasicBlock::iterator
getClearingInsertPoint(MachineBasicBlock &MBB, MachineInstr &ExitMI) {
  if (ExitMI.isTerminator())
    return MBB.getFirstTerminator();
  return MachineBasicBlock::iterator(ExitMI);
}

/// Filter \p Candidates using register operands from \p InsertPt to the end of
/// this exit block. Per-exit filtering lets registers needed by another exit
/// be cleared here. Targets must preserve unmodeled state and live units
/// touched by widened writes.
static BitVector computeRegsToClearAtExit(
    const BitVector &Candidates, const MachineBasicBlock &MBB,
    MachineBasicBlock::const_iterator InsertPt, const TargetRegisterInfo &TRI) {
  // getEnforceableExit() guarantees that execution leaves the function here.
  assert(MBB.succ_empty() && "exit block continues in the function");

  BitVector RegsToZero = Candidates;

  for (const MachineInstr &MI : make_range(InsertPt, MBB.end())) {
    for (const MachineOperand &MO : MI.operands()) {
      if (!MO.isReg() || (MO.isUse() && MO.isUndef()))
        continue;

      MCRegister Reg = MO.getReg();
      if (!Reg)
        continue;

      // Leave disjoint siblings eligible (e.g. ARM S1 when S0 is live).
      for (MCRegAliasIterator Alias(Reg, &TRI, /*IncludeSelf=*/true);
           Alias.isValid(); ++Alias)
        RegsToZero.reset(*Alias);
    }
  }

  return RegsToZero;
}

/// insertClearingSequences - Run the clearing sequence at every exit of \p MF
/// that is in scope.
///
/// This is the one place the steps are ordered and the one place they are
/// emitted; see the comment on ClearingSequence for what the order is and why.
void PEIImpl::insertClearingSequences(MachineFunction &MF) {
  if (!validateInlineAsmForClearing(MF))
    return;

  // Plan once for the function: which steps run cannot depend on the exit, or
  // the sequence would not be one sequence (what a step covers can, and the
  // register clear settles that per exit). Planning before emission also
  // reports a request the target cannot discharge whether or not the function
  // has an exit to emit at.
  ExitClearingPlan Plan;
  planClearingSequence(MF, Plan);

  if (!Plan.anyStepEmits() && !PrintClearingSequence)
    return;

  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  raw_ostream &OS = errs();
  if (PrintClearingSequence)
    OS << "clearing sequence for function '" << MF.getName() << "':\n";

  // Stack emitters may split blocks to form bounded clearing loops. Snapshot
  // exits so newly created blocks are neither skipped nor processed twice.
  SmallVector<MachineInstr *, 8> Exits;
  for (MachineBasicBlock &MBB : MF)
    if (MachineInstr *Exit = getEnforceableExit(MBB))
      Exits.push_back(Exit);

  for (MachineInstr *ExitMI : Exits) {
    MachineBasicBlock &MBB = *ExitMI->getParent();
    // An exit that is in scope is one the sequence can be placed at, so it has
    // a position by construction. Emitting at the end of the block instead
    // would put the sequence after the instruction control leaves through.
    // Nothing reaches this today; it fails the compilation rather than leave
    // an exit silently uncleared.
    MachineBasicBlock::iterator InsertPt = getClearingInsertPoint(MBB, *ExitMI);
    if (InsertPt == MBB.end()) {
      if (Plan.anyStepEmits())
        MF.getFunction().getContext().diagnose(DiagnosticInfoUnsupported{
            MF.getFunction(),
            "clearing sequence could not be placed at an exit of this "
            "function"});
      continue;
    }

    if (PrintClearingSequence)
      OS << "  " << printMBBReference(MBB) << " "
         << getExitKindName(*ExitMI) << ":";

    // What the steps in front of the register clear leave in registers. It is
    // built as the sequence runs at this exit and read by the register clear
    // at this exit; see the comment on scratch registers above.
    BitVector ScratchRegs(TRI.getNumRegs());

    BitVector FlagsScratchRegs(TRI.getNumRegs());
    if (Plan.Flags == ClearingDisposition::Emit) {
      if (!TFI.prepareZeroizeFlags(MBB, InsertPt, FlagsScratchRegs))
        continue;
      ScratchRegs |= FlagsScratchRegs;
    }

    for (ClearingStep Step : ClearingSequence) {
      ClearingDisposition D = Plan.dispositionOf(Step);
      if (D == ClearingDisposition::Emit)
        emitClearingStep(Step, Plan, *ExitMI->getParent(), InsertPt, *ExitMI,
                         ScratchRegs, FlagsScratchRegs);
      if (PrintClearingSequence)
        OS << " " << getClearingStepName(Step) << "="
           << getClearingDispositionName(D);
    }

    if (PrintClearingSequence) {
      // Only when there are any, so that the line a function without a step
      // that declares registers prints is the line it printed before.
      if (ScratchRegs.any()) {
        OS << " scratch=";
        const char *Sep = "";
        for (unsigned Reg : ScratchRegs.set_bits()) {
          OS << Sep << TRI.getName(Reg);
          Sep = ",";
        }
      }
      OS << "\n";
    }
  }

  if (PrintClearingSequence)
    OS << "end clearing sequence for function '" << MF.getName() << "'\n";
}

/// Emit \p Step at \p InsertPt. Register clearing includes earlier steps'
/// \p ScratchRegs and keeps all cleared registers live through later steps.
void PEIImpl::emitClearingStep(ClearingStep Step, const ExitClearingPlan &Plan,
                               MachineBasicBlock &MBB,
                               MachineBasicBlock::iterator &InsertPt,
                               MachineInstr &ExitMI, BitVector &ScratchRegs,
                               const BitVector &FlagsScratchRegs) {
  MachineFunction &MF = *MBB.getParent();
  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  switch (Step) {
  case ClearingStep::ClearStack:
    TFI.emitZeroizeStack(MBB, InsertPt, ScratchRegs);
    // A clearing loop moves the exit to its fallthrough block. The target
    // has now emitted the entire tail, including any implicit exit uses.
    if (MachineBasicBlock *Tail = ExitMI.getParent(); Tail != &MBB) {
      MachineBasicBlock *Body = Tail->getSinglePredecessor();
      assert(Body && "expected a single clearing loop predecessor");
      fullyRecomputeLiveIns({Tail, Body});
    }
    InsertPt = getClearingInsertPoint(*ExitMI.getParent(), ExitMI);
    break;

  case ClearingStep::ClearRegisters: {
    // Filter the mode's candidates using this exit's register requirements.
    BitVector RegsToZero =
        computeRegsToClearAtExit(Plan.CandidateRegsToZero, MBB, InsertPt, TRI);

    // Add scratch after mode filtering: these registers were dirtied by the
    // clearing sequence and need not have been used by the function.
    emitZeroCallUsedRegsWithScratch(std::move(RegsToZero), ScratchRegs, MBB,
                                    InsertPt, ExitMI, RS);
    break;
  }

  case ClearingStep::ClearFlags: {
    // Register clearing retains its definitions at the exit or a FAKE_USE.
    // Carry those dependencies into the final flags step to preserve ordering.
    BitVector ClearedRegs(TRI.getNumRegs());
    for (const MachineInstr &MI : make_range(InsertPt, MBB.end()))
      for (const MachineOperand &MO : MI.operands())
        if (MO.isReg() && MO.isUse() && MO.getReg() &&
            MO.getReg().isPhysical() && !MO.isUndef())
          ClearedRegs.set(MO.getReg());
    TFI.emitZeroizeFlags(MBB, InsertPt, FlagsScratchRegs, ClearedRegs);
    retainClearingState(ClearedRegs, InsertPt, ExitMI);
    break;
  }
  }
}

/// Plan the steps and diagnose unsupported requests in emission order.
void PEIImpl::planClearingSequence(MachineFunction &MF,
                                   ExitClearingPlan &Plan) {
  Plan.Stack = planClearStack(MF);
  Plan.Registers = planClearRegisters(MF, Plan.CandidateRegsToZero);
  if (MF.getFunction().hasFnAttribute("zeroize-flags")) {
    const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();
    if (TFI.supportsZeroizeFlags(MF))
      Plan.Flags = ClearingDisposition::Emit;
    else {
      MF.getFunction().getContext().diagnose(DiagnosticInfoUnsupported{
          MF.getFunction(), "\"zeroize-flags\" is not supported by this target "
                            "or exit protocol"});
      Plan.Flags = ClearingDisposition::Unsupported;
    }
  }

  // A step that runs in front of the register clear leaves the registers it
  // worked through holding what it destroyed, and the register clear is what
  // destroys those in turn. So once such a step runs, the register clear runs
  // with it, whether or not the function asked for one: "zero-call-used-regs"
  // is how a function asks for its own registers to be cleared, and these are
  // not its registers, they are the sequence's. That includes a function that
  // asked for "skip", which declines a clear of what the function itself left
  // in registers and says nothing about what clearing its frame put there. A
  // function without scratch requirements is untouched by this. The flags
  // step also needs its planned zero sources established by register clearing.
  if ((Plan.Stack == ClearingDisposition::Emit ||
       Plan.Flags == ClearingDisposition::Emit) &&
      Plan.Registers == ClearingDisposition::NotRequested)
    Plan.Registers = planClearRegistersForScratch(MF, Plan.CandidateRegsToZero);

  // Flags clearing needs zeroed scratch from the register clear. An unsupported
  // register request has already been diagnosed and cannot supply that scratch.
  if (Plan.Flags == ClearingDisposition::Emit &&
      Plan.Registers == ClearingDisposition::Unsupported)
    Plan.Flags = ClearingDisposition::Unsupported;
}

/// planClearStack - Decide what the ClearStack step does in \p MF, reporting a
/// request the target cannot discharge.
ClearingDisposition PEIImpl::planClearStack(MachineFunction &MF) {
  const Function &F = MF.getFunction();

  if (!F.hasZeroizeStack())
    return ClearingDisposition::NotRequested;

  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();
  if (!TFI.supportsZeroizeStack(MF)) {
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F, "\"zeroize-stack\" is not supported by this target",
        DiagnosticLocation(), DS_Warning});
    return ClearingDisposition::Unsupported;
  }

  return ClearingDisposition::Emit;
}

/// Enable register clearing for scratch alone. Leave the mode's candidate set
/// empty; each exit supplies its own scratch declarations.
ClearingDisposition
PEIImpl::planClearRegistersForScratch(MachineFunction &MF,
                                      BitVector &CandidateRegsToZero) {
  const Function &F = MF.getFunction();
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();
  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();

  // A target that cannot clear registers cannot finish a scratch-using clear
  // either: the sequence would end with the frame's contents in the registers
  // it read them through, which is the disclosure the request was made to
  // prevent. Report it rather than emitting the half that works.
  if (!TFI.supportsZeroCallUsedRegs(MF)) {
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F,
        F.hasFnAttribute("zeroize-flags")
            ? "flags clearing needs register clearing, which is not supported "
              "by this target"
            : "clearing the stack needs the registers it uses to be cleared "
              "afterwards, which is not supported by this target"});
    return ClearingDisposition::Unsupported;
  }

  CandidateRegsToZero.resize(TRI.getNumRegs());
  return ClearingDisposition::Emit;
}

/// planClearRegisters - Decide what the ClearRegisters step does in \p MF, and
/// compute the registers it is allowed to clear.
///
/// What comes out is the candidate set, not the set cleared at any exit.
/// Whether a register can be cleared turns on two things: whether the mode
/// selects it (a question about the function, answered here) and whether it is
/// dead where the sequence runs (a question about one exit, answered by
/// computeRegsToClearAtExit).
ClearingDisposition
PEIImpl::planClearRegisters(MachineFunction &MF,
                            BitVector &CandidateRegsToZero) {
  const Function &F = MF.getFunction();

  if (!F.hasFnAttribute("zero-call-used-regs"))
    return ClearingDisposition::NotRequested;

  using namespace ZeroCallUsedRegs;

  ZeroCallUsedRegsKind ZeroRegsKind = getZeroCallUsedRegsKind(F);
  if (ZeroRegsKind == ZeroCallUsedRegsKind::Skip)
    return ClearingDisposition::NotRequested;

  // Ask the target whether it can discharge the request before computing what
  // to clear. A target that cannot has to say so: emitZeroCallUsedRegs does
  // nothing by default, so going ahead would leave the registers holding the
  // values the attribute exists to destroy, with nothing to tell the caller
  // that they still do.
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();
  if (!TFI.supportsZeroCallUsedRegs(MF)) {
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F, "\"zero-call-used-regs\" is not supported by this target"});
    return ClearingDisposition::Unsupported;
  }

  const bool OnlyGPR = static_cast<unsigned>(ZeroRegsKind) & ONLY_GPR;
  const bool OnlyUsed = static_cast<unsigned>(ZeroRegsKind) & ONLY_USED;
  const bool OnlyArg = static_cast<unsigned>(ZeroRegsKind) & ONLY_ARG;

  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();
  const BitVector Allocatable = TRI.getAllocatableSet(MF);
  BitVector SelectableRegs = Allocatable;
  if (!OnlyGPR && !OnlyArg)
    TFI.addZeroCallUsedRegsCandidates(MF, SelectableRegs);

  // Mark all used registers. Implicit operands count too: an inline asm's
  // clobbers and physical-register outputs, a call's argument and result
  // registers, and whatever a target instruction defines on the side reach
  // here only as implicit operands, and a register the function touched must
  // not be dropped from the set.
  BitVector UsedRegs(TRI.getNumRegs());
  if (OnlyUsed)
    for (const MachineBasicBlock &MBB : MF)
      for (const MachineInstr &MI : MBB) {
        // skip debug instructions
        if (MI.isDebugInstr())
          continue;

        for (const MachineOperand &MO : MI.operands()) {
          if (!MO.isReg())
            continue;

          MCRegister Reg = MO.getReg();
          if (!Reg)
            continue;

          // Include allocatable components even for nonallocatable tuples,
          // e.g. R0 and R1 for ARM's R0_R1 operand.
          for (MCPhysReg SubReg : TRI.subregs_inclusive(Reg))
            if (SelectableRegs[SubReg])
              UsedRegs.set(SubReg);
        }
      }

  // Track argument tuple components independently.
  BitVector LiveIns(TRI.getNumRegs());
  for (const MachineBasicBlock::RegisterMaskPair &LI : MF.front().liveins())
    for (MCPhysReg Reg : TRI.subregs_inclusive(LI.PhysReg))
      if (SelectableRegs[Reg])
        LiveIns.set(Reg);

  CandidateRegsToZero.resize(TRI.getNumRegs());
  for (MCRegister Reg : SelectableRegs.set_bits()) {
    // Skip over fixed registers. A register the target added as a candidate
    // is one it can clear, such as caller-saved state that is never allocated.
    if (Allocatable.test(Reg) && TRI.isFixedRegister(MF, Reg))
      continue;

    // Want only general purpose registers.
    if (OnlyGPR && !TRI.isGeneralPurposeRegister(MF, Reg))
      continue;

    // Want only used registers.
    if (OnlyUsed && !UsedRegs[Reg.id()])
      continue;

    // Want only registers used for arguments.
    if (OnlyArg) {
      if (OnlyUsed) {
        for (MCRegister LiveReg : LiveIns.set_bits()) {
          // Widening to the argument tuple could select unused siblings.
          if (TRI.isSubRegisterEq(Reg, LiveReg))
            CandidateRegsToZero.set(LiveReg);
        }
        continue;
      } else if (!TRI.isArgumentRegister(MF, Reg)) {
        continue;
      }
    }

    CandidateRegsToZero.set(Reg.id());
  }

  // Filter live operands per exit in computeRegsToClearAtExit().

  // Preserve callee-saved registers, including custom additions from call
  // lowering recorded in MachineRegisterInfo.
  for (const MCPhysReg *CSRegs = MF.getRegInfo().getCalleeSavedRegs();
       MCPhysReg CSReg = *CSRegs; ++CSRegs)
    for (MCRegister Reg : TRI.sub_and_superregs_inclusive(CSReg))
      CandidateRegsToZero.reset(Reg.id());

  // Return instructions may omit the return-address operand (e.g. RISC-V
  // PseudoRET), and some calling conventions do not save that register.
  if (MCRegister RAReg = TRI.getRARegister())
    for (MCRegister Reg : TRI.sub_and_superregs_inclusive(RAReg))
      CandidateRegsToZero.reset(Reg.id());

  return ClearingDisposition::Emit;
}

/// Report a clearing request dropped because the function is naked. PEI lays
/// out no frame and writes no epilogue for one, so "zeroize-stack" has nothing
/// to clear and "zero-call-used-regs", emitted into the epilogue, has nowhere
/// to go. Neither can be honored on any target, so the message names the
/// attribute rather than the target and stays true once one implements
/// clearing. Warnings, not errors: a request that cannot be met is no reason to
/// refuse to compile.
void PEIImpl::diagnoseIgnoredZeroizeRequestsOnNakedFunction(
    MachineFunction &MF) {
  const Function &F = MF.getFunction();

  if (!F.hasFnAttribute(Attribute::Naked))
    return;

  if (F.hasFnAttribute("zeroize-flags"))
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F, "\"zeroize-flags\" cannot be honored on a \"naked\" function"});

  if (F.hasZeroizeStack())
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F,
        "\"zeroize-stack\" ignored on a \"naked\" function: no frame is "
        "generated to clear",
        DiagnosticLocation(), DS_Warning});

  using namespace ZeroCallUsedRegs;

  // "skip" asks for no clearing, so nothing is ignored. It must stay silent:
  // the attribute is often set to "skip" wholesale, which would otherwise make
  // naked functions unwritable in a translation unit that opts out.
  if (getZeroCallUsedRegsKind(F) != ZeroCallUsedRegsKind::Skip)
    F.getContext().diagnose(DiagnosticInfoUnsupported{
        F,
        "\"zero-call-used-regs\" ignored on a \"naked\" function: no epilogue "
        "is generated to clear in",
        DiagnosticLocation(), DS_Warning});
}

/// Replace all FrameIndex operands with physical register references and actual
/// offsets.
void PEIImpl::replaceFrameIndicesBackward(MachineFunction &MF) {
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  for (auto &MBB : MF) {
    int SPAdj = 0;
    if (!MBB.succ_empty()) {
      // Get the SP adjustment for the end of MBB from the start of any of its
      // successors. They should all be the same.
      assert(all_of(MBB.successors(), [&MBB](const MachineBasicBlock *Succ) {
        return Succ->getCallFrameSize() ==
               (*MBB.succ_begin())->getCallFrameSize();
      }));
      const MachineBasicBlock &FirstSucc = **MBB.succ_begin();
      SPAdj = TFI.alignSPAdjust(FirstSucc.getCallFrameSize());
      if (TFI.getStackGrowthDirection() == TargetFrameLowering::StackGrowsUp)
        SPAdj = -SPAdj;
    }

    replaceFrameIndicesBackward(&MBB, MF, SPAdj);

    // We can't track the call frame size after call frame pseudos have been
    // eliminated. Set it to zero everywhere to keep MachineVerifier happy.
    MBB.setCallFrameSize(0);
  }
}

/// replaceFrameIndices - Replace all MO_FrameIndex operands with physical
/// register references and actual offsets.
void PEIImpl::replaceFrameIndices(MachineFunction &MF) {
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  for (auto &MBB : MF) {
    int SPAdj = TFI.alignSPAdjust(MBB.getCallFrameSize());
    if (TFI.getStackGrowthDirection() == TargetFrameLowering::StackGrowsUp)
      SPAdj = -SPAdj;

    replaceFrameIndices(&MBB, MF, SPAdj);

    // We can't track the call frame size after call frame pseudos have been
    // eliminated. Set it to zero everywhere to keep MachineVerifier happy.
    MBB.setCallFrameSize(0);
  }
}

bool PEIImpl::replaceFrameIndexDebugInstr(MachineFunction &MF, MachineInstr &MI,
                                          unsigned OpIdx, int SPAdj) {
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();
  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();
  if (MI.isDebugValue()) {

    MachineOperand &Op = MI.getOperand(OpIdx);
    assert(MI.isDebugOperand(&Op) &&
           "Frame indices can only appear as a debug operand in a DBG_VALUE*"
           " machine instruction");
    Register Reg;
    unsigned FrameIdx = Op.getIndex();
    unsigned Size = MF.getFrameInfo().getObjectSize(FrameIdx);

    StackOffset Offset = TFI->getFrameIndexReference(MF, FrameIdx, Reg);
    Op.ChangeToRegister(Reg, false /*isDef*/);

    const DIExpression *DIExpr = MI.getDebugExpression();

    // If we have a direct DBG_VALUE, and its location expression isn't
    // currently complex, then adding an offset will morph it into a
    // complex location that is interpreted as being a memory address.
    // This changes a pointer-valued variable to dereference that pointer,
    // which is incorrect. Fix by adding DW_OP_stack_value.

    if (MI.isNonListDebugValue()) {
      unsigned PrependFlags = DIExpression::ApplyOffset;
      if (!MI.isIndirectDebugValue() && !DIExpr->isComplex())
        PrependFlags |= DIExpression::StackValue;

      // If we have DBG_VALUE that is indirect and has a Implicit location
      // expression need to insert a deref before prepending a Memory
      // location expression. Also after doing this we change the DBG_VALUE
      // to be direct.
      if (MI.isIndirectDebugValue() && DIExpr->isImplicit()) {
        SmallVector<uint64_t, 2> Ops = {dwarf::DW_OP_deref_size, Size};
        bool WithStackValue = true;
        DIExpr = DIExpression::prependOpcodes(DIExpr, Ops, WithStackValue);
        // Make the DBG_VALUE direct.
        MI.getDebugOffset().ChangeToRegister(0, false);
      }
      DIExpr = TRI.prependOffsetExpression(DIExpr, PrependFlags, Offset);
    } else {
      // The debug operand at DebugOpIndex was a frame index at offset
      // `Offset`; now the operand has been replaced with the frame
      // register, we must add Offset with `register x, plus Offset`.
      unsigned DebugOpIndex = MI.getDebugOperandIndex(&Op);
      SmallVector<uint64_t, 3> Ops;
      TRI.getOffsetOpcodes(Offset, Ops);
      DIExpr = DIExpression::appendOpsToArg(DIExpr, Ops, DebugOpIndex);
    }
    MI.getDebugExpressionOp().setMetadata(DIExpr);
    return true;
  }

  if (MI.isDebugPHI()) {
    // Allow stack ref to continue onwards.
    return true;
  }

  // TODO: This code should be commoned with the code for
  // PATCHPOINT. There's no good reason for the difference in
  // implementation other than historical accident.  The only
  // remaining difference is the unconditional use of the stack
  // pointer as the base register.
  if (MI.getOpcode() == TargetOpcode::STATEPOINT) {
    assert((!MI.isDebugValue() || OpIdx == 0) &&
           "Frame indices can only appear as the first operand of a "
           "DBG_VALUE machine instruction");
    Register Reg;
    MachineOperand &Offset = MI.getOperand(OpIdx + 1);
    StackOffset refOffset = TFI->getFrameIndexReferencePreferSP(
        MF, MI.getOperand(OpIdx).getIndex(), Reg, /*IgnoreSPUpdates*/ false);
    assert(!refOffset.getScalable() &&
           "Frame offsets with a scalable component are not supported");
    Offset.setImm(Offset.getImm() + refOffset.getFixed() + SPAdj);
    MI.getOperand(OpIdx).ChangeToRegister(Reg, false /*isDef*/);
    return true;
  }
  return false;
}

void PEIImpl::replaceFrameIndicesBackward(MachineBasicBlock *BB,
                                          MachineFunction &MF, int &SPAdj) {
  assert(MF.getSubtarget().getRegisterInfo() &&
         "getRegisterInfo() must be implemented!");

  const TargetInstrInfo &TII = *MF.getSubtarget().getInstrInfo();
  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();
  const TargetFrameLowering &TFI = *MF.getSubtarget().getFrameLowering();

  RegScavenger *LocalRS = FrameIndexEliminationScavenging ? RS : nullptr;
  if (LocalRS)
    LocalRS->enterBasicBlockEnd(*BB);

  for (MachineBasicBlock::iterator I = BB->end(); I != BB->begin();) {
    MachineInstr &MI = *std::prev(I);

    if (TII.isFrameInstr(MI)) {
      SPAdj -= TII.getSPAdjust(MI);
      TFI.eliminateCallFramePseudoInstr(MF, *BB, &MI);
      continue;
    }

    // Step backwards to get the liveness state at (immedately after) MI.
    if (LocalRS)
      LocalRS->backward(I);

    bool RemovedMI = false;
    for (const auto &[Idx, Op] : enumerate(MI.operands())) {
      if (!Op.isFI())
        continue;

      if (replaceFrameIndexDebugInstr(MF, MI, Idx, SPAdj))
        continue;

      // Eliminate this FrameIndex operand.
      RemovedMI = TRI.eliminateFrameIndex(MI, SPAdj, Idx, LocalRS);
      if (RemovedMI)
        break;
    }

    if (!RemovedMI)
      --I;
  }
}

void PEIImpl::replaceFrameIndices(MachineBasicBlock *BB, MachineFunction &MF,
                                  int &SPAdj) {
  assert(MF.getSubtarget().getRegisterInfo() &&
         "getRegisterInfo() must be implemented!");
  const TargetInstrInfo &TII = *MF.getSubtarget().getInstrInfo();
  const TargetRegisterInfo &TRI = *MF.getSubtarget().getRegisterInfo();
  const TargetFrameLowering *TFI = MF.getSubtarget().getFrameLowering();

  bool InsideCallSequence = false;

  for (MachineBasicBlock::iterator I = BB->begin(); I != BB->end(); ) {
    if (TII.isFrameInstr(*I)) {
      InsideCallSequence = TII.isFrameSetup(*I);
      SPAdj += TII.getSPAdjust(*I);
      I = TFI->eliminateCallFramePseudoInstr(MF, *BB, I);
      continue;
    }

    MachineInstr &MI = *I;
    bool DoIncr = true;
    bool DidFinishLoop = true;
    for (unsigned i = 0, e = MI.getNumOperands(); i != e; ++i) {
      if (!MI.getOperand(i).isFI())
        continue;

      if (replaceFrameIndexDebugInstr(MF, MI, i, SPAdj))
        continue;

      // Some instructions (e.g. inline asm instructions) can have
      // multiple frame indices and/or cause eliminateFrameIndex
      // to insert more than one instruction. We need the register
      // scavenger to go through all of these instructions so that
      // it can update its register information. We keep the
      // iterator at the point before insertion so that we can
      // revisit them in full.
      bool AtBeginning = (I == BB->begin());
      if (!AtBeginning) --I;

      // If this instruction has a FrameIndex operand, we need to
      // use that target machine register info object to eliminate
      // it.
      TRI.eliminateFrameIndex(MI, SPAdj, i, RS);

      // Reset the iterator if we were at the beginning of the BB.
      if (AtBeginning) {
        I = BB->begin();
        DoIncr = false;
      }

      DidFinishLoop = false;
      break;
    }

    // If we are looking at a call sequence, we need to keep track of
    // the SP adjustment made by each instruction in the sequence.
    // This includes both the frame setup/destroy pseudos (handled above),
    // as well as other instructions that have side effects w.r.t the SP.
    // Note that this must come after eliminateFrameIndex, because
    // if I itself referred to a frame index, we shouldn't count its own
    // adjustment.
    if (DidFinishLoop && InsideCallSequence)
      SPAdj += TII.getSPAdjust(MI);

    if (DoIncr && I != BB->end())
      ++I;
  }
}
