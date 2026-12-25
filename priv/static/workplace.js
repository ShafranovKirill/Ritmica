import {installEditors, reconcileEditors} from "./workplace/editors.js";
import {installEntityFocus} from "./workplace/entity-focus.js";
import {showPoint} from "./public-booking/map.js";
import {prepareMapPreview} from "./workplace/map-preview-form.js";
import {chooseFrame, photoUpload} from "./workplace/photo-upload.js";
import {photoGallery} from "./workplace/photo-gallery.js";
import {journalFilterMenu} from "./workplace/journal-filter-menu.js";
import {settingsSectionNavigation} from "./workplace/settings-section-navigation.js";
import {installActionConfirmations, moduleConfirmation} from "./workplace/confirmation.js";
import {installPhoneFields, preparePhone} from "./workplace/phone-field.js";
import {serviceEditor} from "./workplace/service-editor.js";
import {dashboardOrder} from "./workplace/dashboard-order.js";
import {categoryOrder, spaceOrder} from "./workplace/category-order.js";
import {pageCover, publicationForms, publicationWorkbench} from "./workplace/publication.js";
import {adminForms, headerTabs} from "./workplace/admin-forms.js";
import {sortableOrder} from "./workplace/sortable-order.js";
import {bookingEditor} from "./workplace/booking-editor.js";
import {customerPickerResults} from "./workplace/customer-picker.js";
import {commentDraft, closedCommentDraft} from "./workplace/comment-draft.js";
import {entityNotes, groupSheet, journalMoveConfirm} from "./workplace/dialog-hooks.js";
import {filterSelect, filterPeriod, listFilters} from "./workplace/filter-bar.js";
import {journalCalendar} from "./workplace/journal-calendar.js";
import {planCalendar} from "./workplace/plan-calendar.js";
import {workplace} from "./workplace/journal-workplace.js";
import {journalDateCalendar, sidebarJournalCalendar, workspaceSwitcher} from "./workplace/sidebar.js";
import {installWorkTooltip} from "./workplace/tooltip.js";
import {installScheduleActivities} from "./workplace/schedule-activities.js";

// The first paint uses critical CSS, and layout-sensitive hooks start after the complete cascade.
await window.ritmicaWorkplaceReady;

function syncStaffPhoto(image) {
  if (image instanceof HTMLImageElement && image.matches(".staff-avatar img")) {
    image.style.visibility = image.complete && image.naturalWidth === 0 ? "hidden" : "";
  }
}
document.addEventListener("load", event => syncStaffPhoto(event.target), true);
document.addEventListener("error", event => syncStaffPhoto(event.target), true);
document.querySelectorAll(".staff-avatar img").forEach(syncStaffPhoto);

// The SaladUI trigger and panel are siblings. Reveal invalid controls before browser focus.
document.addEventListener("invalid", event => {
  let panel = event.target.closest(".work-disclosure-content");
  while (panel) {
    const item = panel.closest(".work-disclosure-item");
    item.querySelector(":scope > details").open = true;
    panel = item.parentElement.closest(".work-disclosure-content");
  }
}, true);

const csrf = document.querySelector("meta[name='csrf-token']")?.content;

if (csrf) {
  installEditors();
  installEntityFocus();
  installActionConfirmations();
  const setBrowserConnection = () => {
    document.documentElement.classList.toggle("work-browser-offline", !navigator.onLine);
  };
  window.addEventListener("online", setBrowserConnection);
  window.addEventListener("offline", setBrowserConnection);
  setBrowserConnection();

  let activeNavigation;
  const navigationLoading = document.getElementById("work-navigation-loading");
  let navigationTimer;
  function clearNavigationLoading() {
    clearTimeout(navigationTimer);
    activeNavigation = null;
    if (navigationLoading) navigationLoading.hidden = true;
  }
  window.addEventListener("phx:page-loading-start", ({detail}) => {
    if (!["initial", "patch", "redirect"].includes(detail.kind)) return;
    activeNavigation = detail;
    clearTimeout(navigationTimer);
    if (navigationLoading?.hidden) {
      navigationTimer = setTimeout(() => {
        navigationLoading.hidden = false;
      }, 200);
    }
  });
  window.addEventListener("phx:page-loading-stop", ({detail}) => {
    if (detail === activeNavigation) clearNavigationLoading();
  });
  window.addEventListener("offline", clearNavigationLoading);
  const bookingStepOrder = sortableOrder({
    rows: "[data-step]",
    handle: "[data-step-grip]",
    move(hook, row, target) {
      hook.pushEvent("move-booking-step", {step: row.dataset.step, target: target.dataset.step});
    }
  });
  const socket = new window.LiveView.LiveSocket("/work-live", window.Phoenix.Socket, {
    params: {_csrf_token: csrf},
    dom: {
      onPatchEnd: reconcileEditors,
      onNodeAdded(node) { preparePhone(node); },
      onBeforeElUpdated(from, to) {
        if (from.matches("details.journal-settings[open]") && to.matches("details.journal-settings")) to.open = true;
        if (to.matches('input[type="tel"]')) queueMicrotask(() => preparePhone(from));
        if (from.matches(".work-shell") && to.matches(".work-shell")) {
          to.classList.toggle("journal-rail-compact", from.classList.contains("journal-rail-compact"));
          to.classList.toggle("sidebar-expanded", from.classList.contains("sidebar-expanded"));
        }
        if (from.matches(".work-workspace") && to.matches(".work-workspace")) to.inert = from.inert;
        if (from.matches("[data-journal-rail],[data-sidebar-toggle]") && to.matches("[data-journal-rail],[data-sidebar-toggle]")) {
          to.setAttribute("aria-expanded", from.getAttribute("aria-expanded"));
        }
        if (from.matches('dialog[phx-hook="GroupSheet"]:modal') && from.id === to.id) to.open = true;
        if (from.matches(".work-disclosure") && from.id === to.id &&
            from.dataset.defaultOpen === to.dataset.defaultOpen) {
          const selector = ":scope > div > .work-disclosure-item > details";
          const current = from.querySelector(selector);
          const next = to.querySelector(selector);
          if (current && next) {
            if (to.dataset.searchQuery && from.dataset.searchQuery !== to.dataset.searchQuery) current.open = true;
            next.open = current.open;
          }
        }
        if (from.matches(".publication-workbench") && from.id === to.id) {
          to.toggleAttribute("data-view-preview", from.hasAttribute("data-view-preview"));
        }
      }
    },
    hooks: {
      ModuleConfirmation: moduleConfirmation,
      PhotoUpload: photoUpload,
      ScheduleControls: {
        mounted() {
          this.adapt = () => {
            const panel = this.el.querySelector("#schedule-filter-panel");
            const search = this.el.querySelector("#schedule-search");
            const width = this.el.clientWidth;
            const threshold = panel.querySelector(".schedule-activity-controls") ? 1080 : 1040;
            const compact = width < (search ? threshold : 840);
            this.el.toggleAttribute("data-compact", compact);
            if (compact && !panel.hasAttribute("popover")) panel.setAttribute("popover", "auto");
            if (!compact && panel.hasAttribute("popover")) {
              if (panel.matches(":popover-open")) panel.hidePopover();
              panel.removeAttribute("popover");
            }
            if (search) {
              search.placeholder = search.clientWidth < 195 ? search.dataset.searchShortPlaceholder : search.dataset.searchPlaceholder;
            }
          };
          this.panel = this.el.querySelector("#schedule-filter-panel");
          this.staffList = this.el.querySelector("#schedule-staff-list");
          this.onToggle = event => {
            const closing = event.currentTarget;
            const focusLost = document.activeElement === document.body || closing.contains(document.activeElement);
            if (event.newState !== "closed" || !focusLost) return;
            if (closing === this.staffList && this.panel.matches(":popover-open")) {
              this.el.querySelector("#schedule-staff-trigger").focus({preventScroll: true});
            } else if (closing === this.panel && this.panel.hasAttribute("popover")) {
              this.el.querySelector("#schedule-filter-toggle").focus({preventScroll: true});
            }
          };
          this.panel.addEventListener("toggle", this.onToggle);
          this.staffList.addEventListener("toggle", this.onToggle);
          this.resize = new ResizeObserver(this.adapt);
          this.resize.observe(this.el);
          const search = this.el.querySelector("#schedule-search");
          if (search) this.resize.observe(search);
          this.adapt();
        },
        updated() { this.adapt(); },
        destroyed() {
          this.resize.disconnect();
          this.panel.removeEventListener("toggle", this.onToggle);
          this.staffList.removeEventListener("toggle", this.onToggle);
        }
      },
      ScheduleGrid: {
        mounted() {
          this.removeActivities = installScheduleActivities(this.el);
          this.revealToday = () => {
            const date = this.el.querySelector("th[aria-current=date]");
            if (!date) { this.el.scrollLeft = 0; return; }
            const fixedWidth = [...this.el.querySelectorAll("th[rowspan]")].reduce((width, column) => width + column.offsetWidth, 0);
            const offset = date.getBoundingClientRect().left - this.el.getBoundingClientRect().left;
            this.el.scrollLeft += offset - fixedWidth - (this.el.clientWidth - fixedWidth - date.offsetWidth) / 2;
          };
          this.layout = [this.el.dataset.period, this.el.dataset.mode].join("/");
          this.revealToday();
        },
        updated() {
          const layout = [this.el.dataset.period, this.el.dataset.mode].join("/");
          if (this.layout !== layout) {
            this.layout = layout;
            this.revealToday();
          }
        },
        destroyed() { this.removeActivities(); }
      },
      JournalMoveConfirm: journalMoveConfirm,
      BookingEditor: bookingEditor,
      CustomerPickerResults: customerPickerResults,
      BookingStepOrder: bookingStepOrder,
      CategoryOrder: categoryOrder,
      SpaceOrder: spaceOrder,
      ServiceEditor: serviceEditor,
      TeamActionMenu: {
        mounted() {
          const menu = this.el;
          const trigger = menu.parentElement.querySelector("[popovertarget]");
          const place = () => {
            const box = trigger.getBoundingClientRect();
            const gap = 4;
            const below = window.innerHeight - box.bottom;
            const above = below < menu.offsetHeight + gap && box.top > below;
            const top = above ? box.top - menu.offsetHeight - gap : box.bottom + gap;
            menu.style.top = Math.max(gap, top) + "px";
            menu.style.left = Math.max(gap, Math.min(box.right, document.documentElement.clientWidth - gap) - menu.offsetWidth) + "px";
          };
          const events = new AbortController();
          this.stopMenuEvents = () => events.abort();
          menu.addEventListener("toggle", () => {
            this.stopTracking?.();
            if (!menu.matches(":popover-open")) return;
            place();
            const tracking = new AbortController();
            this.stopTracking = () => tracking.abort();
            window.addEventListener("resize", place, {signal: tracking.signal});
            window.addEventListener("scroll", place, {capture: true, passive: true, signal: tracking.signal});
          }, {signal: events.signal});
        },
        destroyed() {
          this.stopTracking?.();
          this.stopMenuEvents();
        }
      },
      StaffDismissFocus: {
        destroyed() {
          requestAnimationFrame(() => document.getElementById("staff-more")?.focus({preventScroll: true}));
        }
      },
      SectionNavigation: {
        mounted() {
          this.form = this.el.closest("form");
          const buttonFor = target => [...this.el.querySelectorAll("[aria-controls]")].find(button => {
            const id = button.getAttribute("aria-controls");
            return button.contains(target) || document.getElementById(id)?.contains(target) ||
              (id.startsWith("branch-location-") && target.closest("[data-location-hours]"));
          });
          this.mark = event => {
            const selected = buttonFor(event.target);
            if (selected) this.active = selected.getAttribute("aria-controls");
            for (const button of this.el.querySelectorAll("[aria-controls]")) {
              if (button.getAttribute("aria-controls") === this.active) button.setAttribute("aria-current", "location");
              else button.removeAttribute("aria-current");
            }
          };
          const profile = this.el.closest(".branch-profile-fields");
          if (profile && !profile.closest("dialog")) {
            this.selectPanel = () => {
              const controls = [...this.el.querySelectorAll("[aria-controls]")];
              for (const button of controls) {
                const id = button.getAttribute("aria-controls");
                document.getElementById(id).hidden = id !== this.active;
              }
              profile.querySelector('[id^="branch-hours-"]').hidden = !this.active.startsWith("branch-location-");
            };
            this.choose = event => {
              const button = event.target.closest("[aria-controls]");
              if (!button) return;
              this.active = button.getAttribute("aria-controls");
              this.selectPanel();
            };
            this.el.addEventListener("click", this.choose, true);
          }
          const buttons = [...this.el.querySelectorAll("[aria-controls]")];
          this.active = buttons[0]?.getAttribute("aria-controls");
          const target = document.getElementById(location.hash.slice(1));
          const fromHash = this.selectPanel && target && buttons.find(button =>
            document.getElementById(button.getAttribute("aria-controls"))?.contains(target));
          if (fromHash) {
            this.active = fromHash.getAttribute("aria-controls");
            const focusTarget = target.id.startsWith("works-") ? target.querySelector("input[type=file]") : target;
            requestAnimationFrame(() => {
              if (!target.isConnected) return;
              target.scrollIntoView({block: "center"});
              focusTarget?.focus({preventScroll: true});
            });
          }
          this.selectPanel?.();
          this.mark({target: this.el});
          this.form.addEventListener("focusin", this.mark);
          if (profile?.hasAttribute("data-location-editor")) {
            this.reveal = event => {
              this.mark(event);
              this.selectPanel?.();
            };
            this.form.addEventListener("ritmica:reveal-location-error", this.reveal);
          }
        },
        updated() {
          this.mark({target: document.activeElement});
          this.selectPanel?.();
        },
        destroyed() {
          this.form.removeEventListener("focusin", this.mark);
          this.form.removeEventListener("ritmica:reveal-location-error", this.reveal);
        }
      },
      PhotoGallery: photoGallery,
      PlanCalendar: planCalendar,
      ImageAttachment: {
        async mounted() {
          const {mountServicePhoto} = await import("./vendor/staff-description.js");
          const frame = this.el.hasAttribute("data-avatar")
            ? (file, opener) => chooseFrame(this.el, file, null, opener, 480)
            : undefined;
          if (this.el.isConnected) this.unmountAttachment = mountServicePhoto(this.el, frame);
        },
        destroyed() { this.unmountAttachment?.(); }
      },
      StaffDescription: { async mounted() { const {StaffDescription} = await import("./vendor/staff-description.js"); if (this.el.isConnected) { this.staffEditorHook = StaffDescription; StaffDescription.mounted.call(this); } }, updated() { this.staffEditorHook?.updated.call(this); }, destroyed() { this.staffEditorHook?.destroyed.call(this); } },
      CommentDraft: commentDraft,
      ClosedCommentDraft: closedCommentDraft,
      Workplace: workplace,
      WorkspaceSwitcher: workspaceSwitcher,
      IntegrationCredentials: {
        mounted() {
          this.handleEvent("integration:saved", ({provider}) => {
            if (this.el.id === "integration-" + provider) this.el.reset();
          });
        }
      },
      AddressField: {
        mounted() {
          const form = this.el.closest("form");
          const status = () => this.el.querySelector("[data-zone-status]");
          const input = this.el.querySelector("[data-client-address]");
          const mapSearch = this.el.querySelector("[data-map-query]");
          const map = this.el.querySelector("[data-point]");
          let manual = false;
          let generation = 0;
          let addressRevision = 0;
          this.onFormChange = event => {
            if (event.target.name === "time_zone" && !this.applyingZone) {
              manual = true;
              if (!map) generation++;
              status().textContent = "";
            }
          };
          this.onZoneClick = event => {
            if (event.target.closest('[data-field-name="time_zone"] [role=option]')) {
              manual = true;
              if (!map) generation++;
              status().textContent = "";
            }
          };
          this.form = form;
          form?.addEventListener("click", this.onZoneClick);
          form?.addEventListener("change", this.onFormChange);
          const field = key => map.querySelector('[name="map_point[' + key + ']"]');
          const preview = map?.querySelector("[data-map-preview]");
          const note = map?.querySelector("[data-point-status]");
          const point = () => ({lat: field("lat").valueAsNumber, lon: field("lon").valueAsNumber});
          const clearConfirmation = (message = "") => {
            field("confirmed").checked = false;
            preview.replaceChildren();
            note.textContent = message;
          };
          const mapOutput = map?.querySelector("[data-map-preview-input]");
          if (mapOutput && form) {
            this.mapPreview = prepareMapPreview(form, () => {
              const {lat, lon} = point();
              const {value: address} = field("address");
              if (field("confirmed").checked && address.trim() && Math.abs(lat) <= 85.051129 && Math.abs(lon) <= 180) {
                return {lat, lon, address};
              }
              return null;
            }, mapOutput, map.querySelector("[data-map-preview-status]"),
              this.el.dataset.mapPending, () => map.dataset.savedPreview);
            map.addEventListener("change", event => {
              if (event.target !== field("confirmed")) return;
              if (event.target.checked && !input.value.trim()) {
                field("confirmed").checked = false;
                note.textContent = this.el.dataset.pointAddress;
                input.focus();
                return;
              }
              const {lat, lon} = point();
              if (event.target.checked && (!Number.isFinite(lat) || !Number.isFinite(lon) ||
                  Math.abs(lat) > 85.051129 || Math.abs(lon) > 180)) {
                clearConfirmation(this.el.dataset.pointCoords);
                field("lat").focus();
                return;
              }
              this.mapPreview.prepare();
            });
          }
          if (map) map.querySelector("[data-preview-point]").onclick = () => {
            const ok = showPoint(preview, point(), true);
            note.textContent = ok ? this.el.dataset.pointReady : this.el.dataset.pointCoords;
          };
          if (mapSearch) {
            const suggest = () => this.pushEventTo(this.el, "suggest", {map_query: mapSearch.value});
            this.el.querySelector("[data-map-search]").addEventListener("click", suggest);
            mapSearch.addEventListener("keydown", event => {
              if (event.key !== "Enter") return;
              event.preventDefault();
              suggest();
            });
          }
          this.el.addEventListener("input", event => {
            if (map && event.target === input) {
              addressRevision++;
              field("address").value = input.value;
              const {lat, lon} = point();
              clearConfirmation(Number.isFinite(lat) && Number.isFinite(lon) ? this.el.dataset.pointEdit : "");
              return;
            }
            if (map && [field("lat"), field("lon")].includes(event.target)) {
              field("source").value = "manual";
              clearConfirmation();
            }
            if (map && event.target === field("confirmed")) return;
            generation++;
            status().textContent = "";
          });
          this.el.addEventListener("click", event => {
            const option = event.target.closest("[data-address-choice]");
            if (!option) return;
            const query = mapSearch ? mapSearch.value.trim() : input.value;
            if (query !== option.closest("[data-query]").dataset.query) return;
            const address = option.dataset.addressChoice;
            if (map) {
              field("lat").value = "";
              field("lon").value = "";
              field("source").value = "manual";
              clearConfirmation(this.el.dataset.pointPending);
            } else {
              input.value = address;
              input.dispatchEvent(new Event("input", {bubbles: true}));
              input.focus();
              if (manual || !form?.querySelector('[name="time_zone"]')) return;
            }
            const request = ++generation;
            const emptyAddressAtRequest = map && !input.value.trim();
            const requestedAddressRevision = addressRevision;
            status().textContent = this.el.dataset.pending;
            this.pushEventTo(this.el, "resolve-zone", {address}, reply => {
              if (generation !== request || !this.el.isConnected || (!map && input.value !== address)) return;
              if (map) {
                if (reply.point) {
                  if (emptyAddressAtRequest && addressRevision === requestedAddressRevision && !input.value.trim()) {
                    input.value = address;
                    input.dispatchEvent(new Event("input", {bubbles: true}));
                  }
                  field("address").value = input.value;
                  field("lat").value = reply.point.lat;
                  field("lon").value = reply.point.lon;
                  field("source").value = "dadata";
                  showPoint(preview, point(), true);
                  note.textContent = reply.point.precise ? this.el.dataset.pointReady : this.el.dataset.pointImprecise;
                } else {
                  note.textContent = this.el.dataset.pointUnavailable;
                }
              }
              if (manual) { status().textContent = ""; return; }
              const radio = [...(form?.querySelectorAll('[name="time_zone"]') || [])].find(item => item.value === reply.zone);
              status().textContent = radio ? "" : this.el.dataset.manual;
              if (radio) {
                this.applyingZone = true;
                radio.checked = true;
                radio.dispatchEvent(new Event("change", {bubbles:true}));
                this.applyingZone = false;
              }
            });
          });
        },
        destroyed() {
          this.mapPreview?.destroy();
          this.form?.removeEventListener("change", this.onFormChange);
          this.form?.removeEventListener("click", this.onZoneClick);
        }
      },
      AdminForms: adminForms,
      SettingsSectionNavigation: settingsSectionNavigation,
      PublicationForms: publicationForms,
      PageCover: pageCover,
      HeaderTabs: headerTabs,
      PublicationWorkbench: publicationWorkbench,
      JournalCalendar: journalCalendar,
      DashboardOrder: dashboardOrder,
      JournalFilterMenu: journalFilterMenu,
      JournalDateCalendar: journalDateCalendar,
      SidebarJournalCalendar: sidebarJournalCalendar,
      EntityNotes: entityNotes,
      GroupSheet: groupSheet,
      ListFilters: listFilters,
      FilterPeriod: filterPeriod,
      FilterSelect: filterSelect
    }
  });
  socket.getSocket().onClose(clearNavigationLoading);
  socket.getSocket().onError(clearNavigationLoading);
  socket.connect();
}

installPhoneFields();
installWorkTooltip();
