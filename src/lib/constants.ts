export const TRANSACTION_TYPES = [
  'interest',
  'contribution',
  'loan_repayment',
  'penalty',
  'donation',
  'other',
  'exit_settlement',
] as const

export type TransactionType = (typeof TRANSACTION_TYPES)[number]

export const PAYMENT_STATUS = ['pending', 'approved', 'rejected'] as const
export type PaymentStatus = (typeof PAYMENT_STATUS)[number]

export const USER_ROLES = ['admin', 'user'] as const
export type UserRole = (typeof USER_ROLES)[number]

/** Account types offered for new/edited bank accounts. The DB CHECK (001) still
 *  admits older types (salary, fixed_deposit, …) so legacy rows stay valid. */
export const BANK_ACCOUNT_TYPES = ['savings', 'current'] as const
export type BankAccountType = (typeof BANK_ACCOUNT_TYPES)[number]

export function isBankAccountType(v: string): v is BankAccountType {
  return (BANK_ACCOUNT_TYPES as readonly string[]).includes(v)
}

/** Installment statuses that still owe money — the "pending EMI" set. Mirrors
 *  the filter `loan_emi_balances` uses for pending_interest / next_due_date. */
export const UNPAID_EMI_STATUSES = ['scheduled', 'partially_paid', 'overdue'] as const
