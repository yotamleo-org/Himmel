# Reads `instabox usage --json`: says which included starts are used up and when new ones come, or nothing when the next start is not refused.
# Reads the answer of a start refused for the rate limit too: says that, and the time InstaBox names.
def at: strings | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})T(?<t>[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?Z$") | "\(.d) \(.t) UTC";
if .error.code? == "rate_limited" then
    "its rate limit was reached" + ((.error.retryAt | at | "; it says to try again from \(.)") // "")
else
    .cost.starts
    | select(has("nextStartUSD") and .nextStartUSD == null)
    | [.windows[] | select((.used | type) == "number" and (.max | type) == "number" and .used >= .max)]
    | max_by(.freesAt // "")
    | {day: "today", hour: "this hour", minute: "this minute"}[.window] as $when
    | select($when)
    | "the included starts for \($when) are used up" + ((.freesAt | at | "; new ones from \(.)") // "")
end
