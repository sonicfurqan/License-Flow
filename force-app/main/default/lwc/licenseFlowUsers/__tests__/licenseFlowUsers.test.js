import { createElement } from "lwc";
import LicenseFlowUsers from "c/licenseFlowUsers";
import getManagedUserDetails from "@salesforce/apex/LicenseFlowDashboardController.getManagedUserDetails";
import searchUsers from "@salesforce/apex/LicenseFlowWizardController.searchUsers";
import enrollUsers from "@salesforce/apex/LicenseFlowWizardController.enrollUsers";
jest.mock(
  "@salesforce/apex/LicenseFlowDashboardController.getManagedUserDetails",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.searchUsers",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.enrollUsers",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.unenrollUser",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.setExcluded",
  () => ({ default: jest.fn() }),
  { virtual: true }
);
jest.mock(
  "@salesforce/apex/LicenseFlowWizardController.reactivateUser",
  () => ({ default: jest.fn() }),
  { virtual: true }
);

const flush = () => new Promise((resolve) => setTimeout(resolve, 0)); // eslint-disable-line @lwc/lwc/no-async-operation
async function render(users, canManage = true) {
  getManagedUserDetails.mockResolvedValue(users);
  searchUsers.mockResolvedValue([
    { Id: "005A", Name: "Ann" },
    { Id: "005B", Name: "Bob" }
  ]);
  const el = createElement("c-license-flow-users", { is: LicenseFlowUsers });
  el.canManage = canManage;
  document.body.appendChild(el);
  await flush();
  return el;
}
const button = (el, text) =>
  [...el.shadowRoot.querySelectorAll("lightning-button")].find((b) =>
    b.label.startsWith(text)
  );
const user = (id, name, last) => ({
  Id: id,
  User__c: `005${id}`,
  User__r: { Name: name },
  Last_Activity__c: last
});

describe("c-license-flow-users", () => {
  afterEach(() => {
    document.body.replaceChildren();
    jest.clearAllMocks();
  });

  it("enrolls the ticked users and tells the parent", async () => {
    const el = await render([]);
    const changed = jest.fn();
    el.addEventListener("changed", changed);
    enrollUsers.mockResolvedValue(1);

    el.shadowRoot.querySelector("lightning-datatable").dispatchEvent(
      new CustomEvent("rowselection", {
        detail: { selectedRows: [{ Id: "005B" }] }
      })
    );
    await flush();
    getManagedUserDetails.mockResolvedValue([user("1", "Bob")]);
    button(el, "Enroll 1 User").click();
    await flush();

    expect(enrollUsers).toHaveBeenCalledWith({ userIds: ["005B"] });
    expect(changed).toHaveBeenCalledTimes(1);
    expect(button(el, "Enroll 1 User")).toBeUndefined();
  });

  it("sorts users by name and filters them", async () => {
    const el = await render([
      user("1", "Zed", "2026-01-01"),
      user("2", "Amy", "2026-02-01")
    ]);
    const table = () => el.shadowRoot.querySelector("lightning-datatable");
    const names = () => table().data.map((u) => u.userName);
    expect(names()).toEqual(["Zed", "Amy"]); // idle longest first
    table().dispatchEvent(
      new CustomEvent("sort", {
        detail: { fieldName: "userUrl", sortDirection: "asc" }
      })
    );
    await flush();
    expect(names()).toEqual(["Amy", "Zed"]);
    el.shadowRoot
      .querySelector("lightning-input")
      .dispatchEvent(new CustomEvent("change", { detail: { value: "ze" } }));
    await flush();
    expect(names()).toEqual(["Zed"]);
  });

  it("gives viewers no actions", async () => {
    const el = await render([user("1", "Zed")], false);
    const table = el.shadowRoot.querySelector("lightning-datatable");
    expect(table.columns.some((c) => c.type === "action")).toBe(false);
    expect(button(el, "Enroll")).toBeUndefined();
  });
});
