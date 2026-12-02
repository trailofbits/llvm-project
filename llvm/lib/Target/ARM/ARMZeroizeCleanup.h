//===-- ARMZeroizeCleanup.h - Fixed-frame EHABI clearing ---------*- C++
//-*-===//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//

#ifndef LLVM_LIB_TARGET_ARM_ARMZEROIZECLEANUP_H
#define LLVM_LIB_TARGET_ARM_ARMZEROIZECLEANUP_H

#include "llvm/ADT/StringRef.h"

namespace llvm {
class MachineFunction;
class MachineInstr;
class MCSymbol;

/// A call to __cxa_end_cleanup that ends a block of a function following the
/// cleanup protocol. This is the form an exit has until PEI has cleared it.
bool isARMZeroizeCleanup(const MachineInstr &MI);
/// The branch to the carrier that replaces such a call once it is cleared.
bool isARMZeroizeCleanupTransfer(const MachineInstr &MI);
/// Whether \p MF has a cleared cleanup exit and so needs its carrier, its
/// continuation and its personalities.
bool hasARMZeroizeCleanup(const MachineFunction &MF);
bool hasARMZeroizeCleanupFrame(const MachineFunction &MF);
/// Whether the registers the carrier reads hold the values it expects at
/// \p MI, which is either form of the exit.
bool hasARMZeroizeCleanupInterface(const MachineInstr &MI);
/// Replace every cleared cleanup call in \p MF with the transfer it stands
/// for. A call that was not cleared is left for the AsmPrinter to reject.
void lowerARMZeroizeCleanupExits(MachineFunction &MF);
MCSymbol *getARMZeroizeSymbol(const MachineFunction &MF, StringRef Kind);
} // namespace llvm

#endif
