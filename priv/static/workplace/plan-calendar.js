function dateKey(date) {
  return date.toISOString().slice(0, 10);
}

export const planCalendar = {
  async mounted() {
    this.pending = 0;
    await import("../vendor/cally.js");
    if (!this.el.isConnected) return;

    this.calendar = this.el.querySelector("calendar-multi");
    this.onChange = event => {
      event.stopPropagation();
      this.pending += 1;
      this.pushEventTo(this.el, "plan_calendar_dates", {dates: this.calendar.value}, () => {
        this.pending -= 1;
        this.updated();
      });
    };
    this.onPageChange = ({detail}) => {
      this.pushEventTo(this.el, "plan_calendar_month", {date: dateKey(detail.start)});
    };
    this.calendar.addEventListener("change", this.onChange);
    this.calendar.addEventListener("pagechange", this.onPageChange);
    this.updated();
  },

  updated() {
    if (!this.calendar || !this.el.isConnected) return;
    const {dates, working, workingOnly} = this.el.dataset;
    if (this.pending === 0 && this.calendar.value !== dates) this.calendar.value = dates;

    if (this.working !== working) {
      this.working = working;
      const workingDates = new Set(working.split(" "));
      this.calendar.getDayParts = date => workingDates.has(dateKey(date)) ? "working" : "";
      if (workingOnly === "true") {
        this.calendar.isDateDisallowed = date => !workingDates.has(dateKey(date));
      }
    }
  },

  destroyed() {
    this.calendar?.removeEventListener("change", this.onChange);
    this.calendar?.removeEventListener("pagechange", this.onPageChange);
  }
};
