# Reads `instabox usage --json`: says which included starts are used up and when new ones come, or nothing when the next start is not refused.
# Reads the answer of a start refused for the rate limit too: says the same from its message, or only that the limit was reached.
def at: strings | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})T(?<t>[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?Z$") | "\(.d) \(.t) UTC";
def used_up($window; $from):
    {day: "today", hour: "this hour", minute: "this minute"}[$window // ""]
    | select(.)
    | "the included starts for \(.) are used up" + (($from | at | "; new ones from \(.)") // "");
if .error.code? == "rate_limited" then
    .error
    | .retryAt as $from
    | used_up(.message | strings | capture("^starts per (?<w>day|hour|minute) limit reached").w; $from)
        // "its rate limit was reached" + (($from | at | "; it says to try again from \(.)") // "")
else
    .cost.starts
    | select(has("nextStartUSD") and .nextStartUSD == null)
    | [.windows[] | select((.used | type) == "number" and (.max | type) == "number" and .used >= .max)]
    | max_by(.freesAt // "")
    | used_up(.window; .freesAt)
end
