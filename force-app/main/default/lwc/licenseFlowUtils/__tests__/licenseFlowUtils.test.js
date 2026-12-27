import { cronToTime, timeToCron, plural } from "c/licenseFlowUtils";

describe("c-license-flow-utils", () => {
  it("round-trips daily schedules", () => {
    expect(cronToTime("0 0 2 * * ?")).toBe("02:00:00.000");
    expect(cronToTime("0 30 23 * * ? *")).toBe("23:30:00.000");
    expect(timeToCron("02:05:00.000")).toBe("0 5 2 * * ?");
    expect(cronToTime(timeToCron("23:30:00.000"))).toBe("23:30:00.000");
  });

  it("leaves anything that is not a simple daily schedule alone", () => {
    ["0 0 2 ? * MON-FRI", "0 0 1,13 * * ?", "", null].forEach((c) =>
      expect(cronToTime(c)).toBeNull()
    );
    expect(timeToCron(null)).toBeNull();
  });

  it("pluralises", () => {
    expect(plural(1, "user")).toBe("1 user");
    expect(plural(0, "user")).toBe("0 users");
  });
});
