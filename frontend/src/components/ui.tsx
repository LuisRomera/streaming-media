import { Check, ChevronDown, Loader2, X, type LucideIcon } from "lucide-react";
import {
  useEffect,
  useEffectEvent,
  useLayoutEffect,
  useRef,
  useState,
  type ButtonHTMLAttributes,
  type InputHTMLAttributes,
  type ReactNode,
} from "react";
import { createPortal } from "react-dom";
import { errorText } from "../lib/api";
import { dismiss, useUi } from "../lib/ui";

export const cx = (...c: (string | false | null | undefined)[]) => c.filter(Boolean).join(" ");

type ButtonProps = ButtonHTMLAttributes<HTMLButtonElement> & {
  variant?: "primary" | "default" | "ghost" | "danger";
  icon?: LucideIcon;
  busy?: boolean;
  /** Shows only the icon on phones. */
  compact?: boolean;
};

export function Button({ variant = "default", icon: Icon, busy, compact, className, children, ...rest }: ButtonProps) {
  const styles = {
    primary: "bg-ink text-bg font-semibold hover:bg-white",
    default: "bg-ink/10 font-medium hover:bg-ink/18",
    ghost: "text-soft hover:bg-ink/10 hover:text-ink",
    danger: "bg-danger/15 font-medium text-danger hover:bg-danger/25",
  }[variant];
  return (
    <button
      type="button"
      {...rest}
      disabled={rest.disabled || busy}
      className={cx(
        "inline-flex h-9 shrink-0 items-center justify-center gap-2 rounded-full text-[13px] whitespace-nowrap transition active:scale-[0.97] disabled:opacity-50",
        compact ? "px-4 max-sm:w-9 max-sm:px-0" : "px-4",
        styles,
        className,
      )}
    >
      {busy ? <Loader2 className="size-4 animate-spin" /> : Icon && <Icon className="size-4 shrink-0" />}
      {compact ? <span className="max-sm:sr-only">{children}</span> : children}
    </button>
  );
}

/** Mark of the photos with movement. */
export const LiveIcon = ({ size = 16, className }: { size?: number; className?: string }) => (
  <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" strokeWidth="2" aria-hidden className={className}>
    <circle cx="12" cy="12" r="2.5" fill="currentColor" stroke="none" />
    <circle cx="12" cy="12" r="6" />
    <circle cx="12" cy="12" r="10" strokeDasharray="0.1 3.4" strokeLinecap="round" />
  </svg>
);

/** A link that looks like a button. */
export const linkButton =
  "inline-flex h-9 shrink-0 items-center justify-center gap-2 rounded-full bg-ink/10 px-4 text-[13px] font-medium whitespace-nowrap transition-colors hover:bg-ink/18";

export function IconButton({
  icon: Icon,
  label,
  active,
  filled,
  className,
  size = 20,
  ...rest
}: ButtonHTMLAttributes<HTMLButtonElement> & { icon: LucideIcon; label: string; active?: boolean; filled?: boolean; size?: number }) {
  return (
    <button
      type="button"
      aria-label={label}
      title={label}
      {...rest}
      className={cx(
        "inline-flex size-9 shrink-0 items-center justify-center rounded-full transition-colors hover:bg-white/10 disabled:opacity-35",
        active ? "text-accent" : "text-soft hover:text-ink",
        className,
      )}
    >
      <Icon size={size} fill={filled ? "currentColor" : "none"} />
    </button>
  );
}

export function Field({ label, ...rest }: InputHTMLAttributes<HTMLInputElement> & { label: string }) {
  return (
    <label className="block text-sm">
      <span className="mb-1.5 block text-soft">{label}</span>
      <input {...rest} className={inputClass} />
    </label>
  );
}
export const inputClass =
  "w-full rounded-xl border border-ink/12 bg-ink/5 px-3.5 py-2.5 text-sm outline-none transition-colors placeholder:text-faint hover:border-ink/20 focus:border-accent focus:bg-ink/8";

/** Track and entries of a row of tabs. */
export const tabsClass = "no-scrollbar flex w-fit max-w-full gap-0.5 overflow-x-auto rounded-full bg-panel p-1";
export const tab = (active: boolean) =>
  cx(
    "inline-flex h-7.5 shrink-0 items-center rounded-full px-3.5 text-[13px] whitespace-nowrap transition-colors",
    active ? "bg-ink/14 font-medium text-ink" : "text-soft hover:text-ink",
  );

/** Look of the buttons that filter or sort a page. */
const chip = (active: boolean) =>
  cx(
    "inline-flex h-9 min-w-0 items-center gap-2 rounded-full border text-[13px] whitespace-nowrap transition-colors",
    active
      ? "border-transparent bg-tint font-medium text-accent hover:brightness-115"
      : "border-line text-soft hover:border-faint/60 hover:bg-ink/5 hover:text-ink aria-expanded:bg-ink/10 aria-expanded:text-ink",
  );

export function Select<T extends string>({
  label,
  value,
  options,
  onChange,
  icon: Icon,
  neutral,
}: {
  label: string;
  value: T;
  options: [T, string][];
  onChange: (v: T) => void;
  icon?: LucideIcon;
  /** Value that means "no filter": the button then shows its label, and otherwise can be cleared. */
  neutral?: T;
}) {
  const [anchor, setAnchor] = useState<HTMLElement | null>(null);
  const active = neutral !== undefined && value !== neutral;
  const text = options.find(([v]) => v === value)?.[1] ?? value;
  const many = options.length > 9;
  return (
    <span className="relative inline-flex min-w-0">
      <button
        type="button"
        aria-label={`${label}: ${text}`}
        aria-haspopup="menu"
        aria-expanded={!!anchor}
        onClick={(e) => setAnchor(anchor ? null : e.currentTarget)}
        className={cx(chip(active), "pl-3.5", active ? "pr-9" : "pr-3")}
      >
        {Icon && <Icon size={15} className="shrink-0" />}
        <span className="truncate">{value === neutral ? label : text}</span>
        {!active && <ChevronDown size={15} className={cx("shrink-0 opacity-70 transition-transform", anchor && "rotate-180")} />}
      </button>
      {active && (
        <button
          type="button"
          aria-label={`Clear ${label.toLowerCase()}`}
          title="Clear"
          onClick={() => onChange(neutral)}
          className="absolute top-1.25 right-1.25 flex size-6.5 items-center justify-center rounded-full text-accent hover:bg-accent/20"
        >
          <X size={14} />
        </button>
      )}
      {anchor && (
        <Popup anchor={anchor} title={label} onClose={() => setAnchor(null)} className={many ? "sm:w-96" : undefined}>
          <div className={cx(many && "columns-2 gap-1")}>
            {options.map(([v, name]) => (
              <button
                key={v}
                type="button"
                role="menuitemradio"
                aria-checked={v === value}
                onClick={() => {
                  setAnchor(null);
                  onChange(v);
                }}
                className={cx(menuItem, "break-inside-avoid justify-between", v === value && "font-medium text-accent")}
              >
                <span className="min-w-0 truncate">{name}</span>
                {v === value && <Check size={15} className="shrink-0" />}
              </button>
            ))}
          </div>
        </Popup>
      )}
    </span>
  );
}

/** Filter that is either on or off. */
export function Toggle({
  label,
  icon: Icon,
  checked,
  onChange,
}: {
  label: string;
  icon: LucideIcon;
  checked: boolean;
  onChange: (v: boolean) => void;
}) {
  return (
    <button type="button" aria-pressed={checked} onClick={() => onChange(!checked)} className={cx(chip(checked), "px-3.5")}>
      {checked ? <Check size={15} className="shrink-0" /> : <Icon size={15} className="shrink-0" />}
      {label}
    </button>
  );
}

export function Switch({ checked, onChange, label }: { checked: boolean; onChange: (v: boolean) => void; label: string }) {
  return (
    <button
      type="button"
      role="switch"
      aria-checked={checked}
      onClick={() => onChange(!checked)}
      className="inline-flex items-center gap-2.5 text-sm text-soft hover:text-ink"
    >
      <span className={cx("relative h-6 w-10.5 rounded-full transition-colors", checked ? "bg-accent" : "bg-line")}>
        <span className={cx("absolute top-1 size-4 rounded-full transition-all", checked ? "left-5.5 bg-accent-ink" : "left-1 bg-ink")} />
      </span>
      {label}
    </button>
  );
}

export const Spinner = ({ className }: { className?: string }) => (
  <div className={cx("flex justify-center py-16 text-faint", className)} role="status" aria-label="Loading">
    <Loader2 className="size-6 animate-spin" />
  </div>
);

export function Empty({ icon: Icon, title, children }: { icon: LucideIcon; title: string; children?: ReactNode }) {
  return (
    <div className="mx-auto flex max-w-sm flex-col items-center gap-3 px-4 py-20 text-center">
      <span className="mb-1 flex size-16 items-center justify-center rounded-full bg-panel text-soft ring-1 ring-ink/8 ring-inset">
        <Icon className="size-7" strokeWidth={1.5} />
      </span>
      <h2 className="display text-lg">{title}</h2>
      {children && <div className="space-y-4 text-sm text-soft">{children}</div>}
    </div>
  );
}

export function Failure({ error, retry }: { error: unknown; retry?: () => void }) {
  return (
    <div className="mx-auto max-w-sm px-4 py-20 text-center text-sm text-soft">
      <p>{errorText(error)}</p>
      {retry && (
        <Button className="mt-4" onClick={retry}>
          Try again
        </Button>
      )}
    </div>
  );
}

export function PageHeader({ title, children }: { title: ReactNode; children?: ReactNode }) {
  return (
    <header className="mb-6 flex flex-wrap items-center justify-between gap-x-6 gap-y-4">
      <h1 className="display min-w-0 truncate pb-0.5 text-[28px] md:text-[34px]">{title}</h1>
      {children && <div className="flex flex-wrap items-center gap-2.5">{children}</div>}
    </header>
  );
}

export function Modal({
  title,
  onClose,
  children,
  footer,
  wide,
}: {
  title: string;
  onClose: () => void;
  children: ReactNode;
  footer?: ReactNode;
  wide?: boolean;
}) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const d = ref.current;
    if (d && !d.open) d.showModal();
  }, []);
  return createPortal(
    <dialog
      ref={ref}
      onCancel={(e) => {
        e.preventDefault();
        onClose();
      }}
      onMouseDown={(e) => e.target === e.currentTarget && onClose()}
      onKeyDown={(e) => e.stopPropagation()}
      className={cx(
        "max-h-[85dvh] w-[calc(100vw-2rem)] menu-in rounded-3xl bg-sheet p-0 shadow-2xl ring-1 ring-ink/10 open:flex open:flex-col",
        wide ? "max-w-2xl" : "max-w-md",
      )}
    >
      <div className="flex items-center justify-between gap-4 pt-5 pr-4 pb-3 pl-6">
        <h2 className="display truncate text-lg">{title}</h2>
        <IconButton icon={X} label="Close" onClick={onClose} />
      </div>
      <div className="min-h-0 flex-1 overflow-y-auto px-6 pb-6">{children}</div>
      {footer && <div className="flex justify-end gap-2 px-6 pt-2 pb-5">{footer}</div>}
    </dialog>,
    document.body,
  );
}

export const menuItem =
  "flex w-full items-center gap-3 rounded-lg px-3 py-2 text-left text-[13px] outline-none hover:bg-ink/10 focus-visible:bg-ink/10 max-sm:py-3 max-sm:text-sm";

/** Panel next to the button that opened it, or a sheet at the bottom of the screen on phones. */
function Popup({
  anchor,
  title,
  onClose,
  className,
  children,
}: {
  anchor: HTMLElement;
  title: string;
  onClose: () => void;
  className?: string;
  children: ReactNode;
}) {
  const layer = useRef<HTMLDivElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  const [sheet] = useState(() => window.innerWidth < 640);
  const close = useEffectEvent(onClose);

  useLayoutEffect(() => {
    const el = panel.current;
    if (!el) return;
    // Above everything else, also over dialogs and in fullscreen.
    layer.current?.showPopover?.();
    if (!sheet) {
      const box = anchor.getBoundingClientRect();
      const { offsetWidth: width, offsetHeight: height } = el;
      const below = box.bottom + 6 + height < window.innerHeight;
      // Grows towards the side with more room.
      const left = box.left + box.right < window.innerWidth ? box.left : box.right - width;
      el.style.top = `${Math.max(8, below ? box.bottom + 6 : box.top - height - 6)}px`;
      el.style.left = `${Math.max(8, Math.min(left, window.innerWidth - width - 8))}px`;
    }
    (el.querySelector<HTMLElement>("[aria-checked=true]") ?? el.querySelector("button"))?.focus({ preventScroll: !sheet });
    return () => {
      // Not when the choice moved the focus somewhere else, such as a dialog.
      if (!document.activeElement || document.activeElement === document.body || el.contains(document.activeElement)) anchor.focus({ preventScroll: true });
    };
  }, [anchor, sheet]);
  useEffect(() => {
    const outside = (e: Event) => {
      const at = e.target as Node;
      if (!sheet && !panel.current?.contains(at) && !anchor.contains(at)) close();
    };
    const resized = () => close();
    window.addEventListener("pointerdown", outside, true);
    window.addEventListener("scroll", outside, true);
    window.addEventListener("resize", resized);
    return () => {
      window.removeEventListener("pointerdown", outside, true);
      window.removeEventListener("scroll", outside, true);
      window.removeEventListener("resize", resized);
    };
  }, [anchor, sheet]);

  return createPortal(
    <div
      ref={layer}
      popover="manual"
      onClick={(e) => {
        e.stopPropagation();
        if (e.target === e.currentTarget) onClose();
      }}
      onKeyDown={(e) => {
        e.stopPropagation();
        const buttons = [...e.currentTarget.querySelectorAll("button")];
        const i = buttons.indexOf(document.activeElement as HTMLButtonElement);
        const next = { ArrowDown: i + 1, ArrowUp: i - 1, Home: 0, End: -1 }[e.key];
        if (e.key === "Escape" || e.key === "Tab") onClose();
        else if (next !== undefined) buttons.at(next % buttons.length)?.focus();
        else return;
        e.preventDefault();
      }}
      className={cx(
        "fixed inset-0 z-50 m-0 size-full max-h-none max-w-none border-0 p-0 text-ink",
        sheet ? "backdrop-in bg-black/55" : "pointer-events-none bg-transparent",
      )}
    >
      <div
        ref={panel}
        role="menu"
        aria-label={title}
        className={cx(
          "pointer-events-auto fixed overflow-y-auto overscroll-contain",
          sheet
            ? "sheet-in inset-x-0 bottom-0 max-h-[75dvh] rounded-t-3xl bg-sheet px-3 pb-[calc(0.75rem+env(safe-area-inset-bottom))]"
            : cx("glass menu-in max-h-[70dvh] min-w-48 rounded-2xl p-1.5", className),
        )}
      >
        {sheet && (
          <div className="sticky top-0 bg-sheet px-3 pt-2.5 pb-2">
            <div className="mx-auto mb-3 h-1 w-9 rounded-full bg-faint/50" />
            <p className="text-sm font-medium">{title}</p>
          </div>
        )}
        {children}
      </div>
    </div>,
    // Whatever is outside an open dialog can't be used.
    anchor.closest("dialog") ?? document.body,
  );
}

export interface MenuItem {
  label: string;
  icon?: LucideIcon;
  onSelect: () => void;
  danger?: boolean;
  /** Draws a line above, to start another group. */
  separate?: boolean;
}

/** Button with a menu of actions. */
export function Menu({
  items,
  icon,
  label,
  className,
}: {
  items: (MenuItem | false | null | undefined)[];
  icon: LucideIcon;
  label: string;
  className?: string;
}) {
  const [anchor, setAnchor] = useState<HTMLElement | null>(null);
  return (
    <span
      className="inline-flex"
      onClick={(e) => {
        e.stopPropagation();
        e.preventDefault();
      }}
      onDoubleClick={(e) => e.stopPropagation()}
    >
      <IconButton
        icon={icon}
        label={label}
        aria-haspopup="menu"
        aria-expanded={!!anchor}
        className={className}
        onClick={(e) => setAnchor(anchor ? null : e.currentTarget)}
      />
      {anchor && (
        <Popup anchor={anchor} title={label} onClose={() => setAnchor(null)}>
          {items
            .filter((i) => !!i)
            .map(({ label: text, icon: Icon, onSelect, danger, separate }) => (
              <div key={text} className={cx(separate && "mt-1.5 border-t border-ink/10 pt-1.5")}>
                <button
                  role="menuitem"
                  type="button"
                  onClick={() => {
                    setAnchor(null);
                    onSelect();
                  }}
                  className={cx(menuItem, danger && "text-danger")}
                >
                  {Icon && <Icon size={16} className={cx("shrink-0", !danger && "text-soft")} />}
                  {text}
                </button>
              </div>
            ))}
        </Popup>
      )}
    </span>
  );
}

export function Tabs<T extends string>({
  value,
  tabs,
  onChange,
}: {
  value: T;
  tabs: [T, string][];
  onChange: (v: T) => void;
}) {
  return (
    <div role="tablist" className={tabsClass}>
      {tabs.map(([v, text]) => (
        <button
          key={v}
          role="tab"
          type="button"
          aria-selected={v === value}
          onClick={() => onChange(v)}
          className={tab(v === value)}
        >
          {text}
        </button>
      ))}
    </div>
  );
}

/** Image that fades in and falls back to a neutral icon. */
export function Picture({
  src,
  alt = "",
  icon: Icon,
  className,
}: {
  src: string | null | undefined;
  alt?: string;
  icon: LucideIcon;
  className?: string;
}) {
  const [failed, setFailed] = useState<string | null>(null);
  return (
    <div className={cx("flex items-center justify-center overflow-hidden bg-raised", className)}>
      {src && failed !== src ? (
        <img
          src={src}
          alt={alt}
          loading="lazy"
          decoding="async"
          draggable={false}
          onError={() => setFailed(src)}
          className="size-full object-cover"
        />
      ) : (
        <Icon className="size-1/4 max-w-10 text-faint" strokeWidth={1.3} />
      )}
    </div>
  );
}

export function ProgressBar({ value, className }: { value: number | null; className?: string }) {
  return (
    <div className={cx("h-1.5 overflow-hidden rounded-full bg-ink/12", className)}>
      <div
        className={cx("h-full rounded-full bg-accent transition-[width]", value === null && "w-1/3 animate-pulse")}
        style={value === null ? undefined : { width: `${Math.min(100, value * 100)}%` }}
      />
    </div>
  );
}

function DialogHost() {
  const dialog = useUi((s) => s.dialog);
  const [value, setValue] = useState("");
  useEffect(() => setValue(dialog?.input?.value ?? ""), [dialog]);
  if (!dialog) return null;
  const finish = (v: string | null) => {
    useUi.setState({ dialog: null });
    dialog.resolve(v);
  };
  const ready = !dialog.input || value.trim() !== "";
  return (
    <Modal
      title={dialog.title}
      onClose={() => finish(null)}
      footer={
        <>
          <Button variant="ghost" onClick={() => finish(null)}>
            Cancel
          </Button>
          <Button
            variant={dialog.danger ? "danger" : "primary"}
            disabled={!ready}
            onClick={() => finish(dialog.input ? value.trim() : "")}
          >
            {dialog.action}
          </Button>
        </>
      }
    >
      {dialog.body && <p className="text-sm whitespace-pre-line text-soft">{dialog.body}</p>}
      {dialog.input && (
        <form
          onSubmit={(e) => {
            e.preventDefault();
            if (ready) finish(value.trim());
          }}
        >
          <Field label={dialog.input.label} value={value} autoFocus onChange={(e) => setValue(e.target.value)} />
        </form>
      )}
    </Modal>
  );
}

export function Overlays() {
  const toasts = useUi((s) => s.toasts);
  const host = useRef<HTMLDivElement>(null);
  // A popover shown last is above open dialogs, which live in the browser's top layer.
  useEffect(() => {
    const el = host.current;
    if (!el?.showPopover) return;
    if (el.matches(":popover-open")) el.hidePopover();
    if (toasts.length) el.showPopover();
  }, [toasts]);
  return (
    <>
      <DialogHost />
      <div
        ref={host}
        popover="manual"
        aria-live="polite"
        className="pointer-events-none fixed inset-x-0 top-auto bottom-40 m-0 lg:bottom-28 w-full flex-col items-center gap-2 bg-transparent px-4 text-ink open:flex"
      >
        {toasts.map((t) => (
          <button
            key={t.id}
            type="button"
            onClick={() => dismiss(t.id)}
            className={cx(
              "glass menu-in pointer-events-auto max-w-lg rounded-2xl px-5 py-3 text-left text-sm",
              t.error && "text-danger",
            )}
          >
            {t.text}
          </button>
        ))}
      </div>
    </>
  );
}
