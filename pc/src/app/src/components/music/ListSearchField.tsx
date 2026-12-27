import { Search, X } from 'lucide-react';

/** A field that narrows the list under it as you type: the Settings' and the history's. */
export function ListSearchField({ value, onChange, placeholder }: { value: string; onChange: (value: string) => void; placeholder: string }) {
  return (
    <form className="relative flex items-center" role="search" onSubmit={(e) => e.preventDefault()}>
      <Search size={15} strokeWidth={2.4} className="pointer-events-none absolute left-2.5 text-secondary" aria-hidden="true" />
      <input
        className="h-[38px] w-full rounded-pill border border-search-border bg-page pt-1.5 pr-[30px] pb-[5px] pl-7 type-body text-primary placeholder:text-tertiary [&::-webkit-search-cancel-button]:hidden"
        type="search"
        value={value}
        placeholder={placeholder}
        aria-label={placeholder}
        autoComplete="off"
        spellCheck={false}
        onChange={(e) => onChange(e.currentTarget.value)}
      />
      {value && (
        <button
          type="button"
          className="absolute right-[9px] grid size-4 place-items-center rounded-full bg-tertiary text-page"
          aria-label="Clear"
          onClick={() => onChange('')}
        >
          <X size={12} strokeWidth={3} />
        </button>
      )}
    </form>
  );
}
