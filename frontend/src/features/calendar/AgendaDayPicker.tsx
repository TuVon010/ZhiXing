export function dayKey(date: Date) {
  const month = String(date.getMonth() + 1).padStart(2, "0");
  const day = String(date.getDate()).padStart(2, "0");
  return `${date.getFullYear()}-${month}-${day}`;
}

function dateOf(day: string) { return new Date(`${day}T12:00`); }

export function isOnDay(start: string | null | undefined, end: string | null | undefined, day: string) {
  if (!start) return false;
  const when = new Date(start);
  if (!Number.isFinite(when.getTime()) || !day) return false;
  if (dayKey(when) === day) return true;
  const startOfDay = new Date(`${day}T00:00`);
  return when < startOfDay && !!end && new Date(end) > startOfDay;
}

const dateLabel = new Intl.DateTimeFormat("zh-CN", { month: "long", day: "numeric", weekday: "long" });
const weekday = new Intl.DateTimeFormat("zh-CN", { weekday: "short" });

export function AgendaDayPicker({ day, onDay }: { day: string; onDay: (day: string) => void }) {
  const selected = dateOf(day);
  const today = dayKey(new Date());
  // Start the displayed week on Monday, using calendar dates so daylight-saving changes are harmless.
  const monday = new Date(selected);
  monday.setDate(monday.getDate() - ((monday.getDay() + 6) % 7));
  return <>
    <div className="zx-calendar-week" role="group" aria-label="本周日期">
      {Array.from({ length: 7 }, (_, index) => {
        const date = new Date(monday); date.setDate(date.getDate() + index);
        const value = dayKey(date);
        return <button type="button" key={value} aria-label={dateLabel.format(date)} aria-pressed={day === value}
          data-today={today === value || undefined} onClick={() => onDay(value)}>
          <small>{weekday.format(date).replace("周", "")}</small><strong>{date.getDate()}</strong>
        </button>;
      })}
    </div>
    <label className="zx-calendar-date">跳到日期<input type="date" value={day} onChange={(event) => {
      if (event.target.value && Number.isFinite(dateOf(event.target.value).getTime())) onDay(event.target.value);
    }} /></label>
  </>;
}
