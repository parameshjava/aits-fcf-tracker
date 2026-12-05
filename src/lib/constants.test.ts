import { describe, expect, it } from 'vitest'
import { isBankAccountType } from './constants'

describe('isBankAccountType', () => {
  it('accepts only savings and current', () => {
    expect(isBankAccountType('savings')).toBe(true)
    expect(isBankAccountType('current')).toBe(true)
  })

  it('rejects legacy, empty and differently-cased values', () => {
    for (const v of ['salary', 'fixed_deposit', 'recurring', 'other', '', 'Savings']) {
      expect(isBankAccountType(v)).toBe(false)
    }
  })
})
