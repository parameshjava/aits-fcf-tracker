'use client'

import { InputNumber } from 'primereact/inputnumber'
import { cn } from '@/lib/utils'

type PrAmountInputProps = {
  value: number | null
  onChange: (value: number | null) => void
  disabled?: boolean
  placeholder?: string
  className?: string
  id?: string
  /** Form field name — emits a hidden input carrying the raw numeric value
   * (no grouping), ready for `parseFloat` in server actions via FormData. */
  name?: string
  /** Marks the hidden input required (only enforced when value is null). */
  required?: boolean
  /** Stacked +/- stepper increment, in whole rupees. Pick per field (e.g. 500
   *  for contributions, 1000 for loan amounts). Defaults to 1. */
  step?: number
  /** Optional clamps for the stepper buttons. */
  min?: number
  max?: number
}

// Rupee input. Locale pinned to en-IN so grouping renders 1,00,000-style
// (lakh grouping), consistent with formatRupees. Currency mode shows ₹.
// Renders the PrimeReact "stacked" stepper (up/down buttons on the right),
// matching the app-wide numeric-input style; `step` is per-field whole rupees.
// NOTE: the old AmountInput's number-to-words `showWords` helper is NOT
// built in here — call sites that need it keep rendering it themselves.
export function PrAmountInput({
  value, onChange, disabled, placeholder, className, id, name, required,
  step = 1, min, max,
}: PrAmountInputProps) {
  return (
    <>
      {name && (
        <input
          type="hidden"
          name={name}
          value={value ?? ''}
          required={required && value === null}
        />
      )}
      <InputNumber
        inputId={id}
        value={value}
        onValueChange={(e) => onChange(e.value ?? null)}
        mode="currency"
        currency="INR"
        locale="en-IN"
        showButtons
        buttonLayout="stacked"
        step={step}
        min={min}
        max={max}
        disabled={disabled}
        placeholder={placeholder}
        // `flex` (not PrimeReact's default inline-flex) keeps the field block-
        // level, so a label's text always sits ABOVE it even when width is
        // capped (e.g. max-w-* / w-32) rather than flowing beside it.
        className={cn('flex w-full', className)}
      />
    </>
  )
}
