import { ShowToastEvent } from "lightning/platformShowToastEvent";

export const STATUS_LABEL = {
  Active: "Active",
  Deactivated_By_System: "Deactivated by LicenseFlow",
  Deactivated_Manual: "Deactivated by an admin",
  Pending_First_Login: "Never logged in",
  Excluded: "Always kept active"
};

export const SOURCE_LABEL = {
  SSO_Login: "SSO login",
  Daily_Job: "Nightly job",
  Manual: "Admin",
  Out_Of_Band: "External app"
};

export function errorMessage(e) {
  return e?.body?.message || e?.message || "Something went wrong. Try again.";
}

export function toast(cmp, title, message, variant = "success") {
  cmp.dispatchEvent(new ShowToastEvent({ title, message, variant }));
}

export function toastError(cmp, title, e) {
  cmp.dispatchEvent(
    new ShowToastEvent({
      title,
      message: errorMessage(e),
      variant: "error",
      mode: "sticky"
    })
  );
}

export const plural = (n, one, many = `${one}s`) =>
  `${n} ${n === 1 ? one : many}`;

/** '0 30 2 * * ?' -> '02:30:00.000'. Null when the schedule isn't a simple daily one. */
export function cronToTime(cron) {
  const m = /^0 (\d{1,2}) (\d{1,2}) \* \* \?( \*)?$/.exec((cron || "").trim());
  return m ? `${m[2].padStart(2, "0")}:${m[1].padStart(2, "0")}:00.000` : null;
}

/** '02:30:00.000' -> '0 30 2 * * ?' */
export function timeToCron(time) {
  if (!time) return null;
  const [h, min] = time.split(":").map(Number);
  return `0 ${min} ${h} * * ?`;
}
