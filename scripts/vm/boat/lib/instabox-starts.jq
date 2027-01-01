# Reads `instabox usage --json`. Says which included starts are used up and when new ones come; says nothing when the next start is not refused.
.cost.starts
| select(has("nextStartUSD") and .nextStartUSD == null)
| [.windows[] | select((.used | type) == "number" and ((.max // .included) | type) == "number" and .used >= (.max // .included))]
| max_by(.freesAt // "")
| {day: "today", hour: "this hour", minute: "this minute"}[.window] as $when
| select($when)
| "the included starts for \($when) are used up" + ((.freesAt // "" | capture("^(?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})T(?<t>[0-9]{2}:[0-9]{2}:[0-9]{2})([.][0-9]+)?Z$") | "; new ones from \(.d) \(.t) UTC") // "")
