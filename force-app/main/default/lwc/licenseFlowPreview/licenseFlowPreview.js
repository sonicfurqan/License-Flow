import { LightningElement, api } from "lwc";
import getPreview from "@salesforce/apex/LicenseFlowDashboardController.getPreview";
import { errorMessage } from "c/licenseFlowUtils";

const MAX_ROWS = 10;

export default class LicenseFlowPreview extends LightningElement {
  plan;
  error;

  columns = [
    {
      label: "User",
      fieldName: "userUrl",
      type: "url",
      typeAttributes: { label: { fieldName: "userName" } }
    },
    { label: "Last seen", fieldName: "lastSeen", type: "date" },
    { label: "Why", fieldName: "reason", wrapText: true },
    { label: "If it ran now", fieldName: "outcome" }
  ];

  connectedCallback() {
    this.refresh();
  }

  @api
  async refresh() {
    try {
      this.plan = await getPreview();
      this.error = undefined;
    } catch (e) {
      this.error = errorMessage(e);
    }
  }

  get rows() {
    // Never hide someone who is about to be deactivated.
    return this.plan.candidates
      .slice(0, Math.max(MAX_ROWS, this.plan.deactivateCount))
      .map((c) => ({
        ...c,
        userUrl: `/${c.userId}`,
        outcome: c.willDeactivate ? "Deactivated" : "Stays active"
      }));
  }

  /** When short, the message already explains why nobody is listed. */
  get isOnTarget() {
    return this.plan.deficit === 0;
  }

  get hiddenCount() {
    return this.plan.candidates.length - this.rows.length;
  }
}
