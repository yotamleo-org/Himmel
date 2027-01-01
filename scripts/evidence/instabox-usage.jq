# The one reader of InstaBox's usage answers: `include "instabox-usage";` with `jq -L` on this folder.
def money: type == "number" and . >= 0;

# Reads `instabox usage --json`: this month in dollars, or nothing when a figure cannot be read.
#   allowance, credit  what is left of the plan's month, and of bought credit
#   left               what a new machine may use: both, or less where the monthly spend cap ends sooner
#   past_plan          used past the plan; unrated: paid starts InstaBox has not put into the cost yet
def figures:
    .cost
    | (if has("extraStartsUSD") then .extraStartsUSD elif .starts.extraMonthUSD == 0 then 0 else null end) as $rated
    | select(all(.allowanceUSD, .creditsUSD, .costUSD, .overageUSD, .starts.extraMonthUSD, $rated, (.remainingUSD | if . == null then 0 else . end); money))
    | ([.starts.extraMonthUSD - $rated, 0] | max) as $unrated
    | (.costUSD + $unrated) as $spent
    | ([.allowanceUSD - $spent, 0] | max) as $allowance
    | (.creditsUSD - ([$spent - ([.allowanceUSD, .costUSD] | max), 0] | max)) as $credit
    | {$allowance, $credit, $unrated, past_plan: ($spent - .allowanceUSD),
        left: ([$allowance + $credit, (.remainingUSD | values - $unrated)] | min * 1000000 | round / 1000000)};

# Reads the usage answer: says why no money may be used for a new machine, or "" when it may. $limit is maxCredit of the user's instabox entry, or null.
def money_refused($limit):
    ([figures?][0]) as $f
    | (.cost? // null)
    | if $f and $limit == null and $f.allowance <= 2 then
        "the plan's allowance is used up, and bought credit is used only when maxCredit is set on the instabox entry in vm.places"
    elif ($f and $f.left > 2
        and (.starts.extraStarts == "pay" and $f.credit > 2
            or .overageUSD == 0 and (.starts.extraStarts != "pay" or .starts.nextStartUSD == 0))) | not then
        "no money left on the plan, in bought credit or under the spend cap, or it cannot be read"
    elif $limit != null and ((.creditsUsedUSD | money) and (.starts.nextStartUSD | money)
        and ([.creditsUsedUSD + $f.unrated, $f.past_plan] | max) + .starts.nextStartUSD + 2 < $limit | not) then
        "the credit used reaches maxCredit, or cannot be read"
    else "" end;

def at: strings | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})T(?<t>[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?Z$") | "\(.d) \(.t) UTC";
def used_up($window; $from):
    {day: "today", hour: "this hour", minute: "this minute"}[$window // ""]
    | select(.)
    | "the included starts for \(.) are used up" + (($from | at | "; new ones from \(.)") // "");
# Reads the usage answer: says which included starts are used up and when new ones come, or nothing when the next start is not refused.
# Reads the answer of a start refused for the rate limit too: says the same from its message, or only that the limit was reached.
def used_up:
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
    end;
