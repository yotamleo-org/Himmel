# How a page that explains something looks

For pages that explain one thing to a person: how a change is checked, how work is planned, what a goal is. The operator chose this look on 2 January 2027 and wants to keep it.

Start from [page-design/example.html](page-design/example.html): copy it with `page.css` and `page.js`, then change the words. The example reaches the colours and fonts with `../../../scripts/config-ui/public/`, in `example.html` and at the top of `page.css`. Change these paths when your copy is not three folders deep. The pages of the config UI have their own style sheets, but share the colours and the type.

## What stands where

1. The name of the thing, and one or two sentences: what it is, what the reader gets from it.
2. **Where we are:** what works today and what does not, in one sentence.
3. The three marks.
4. The way from start to end, as a drawing.
5. One real example, before and after.
6. Numbers, then tables for what is left.
7. At most one question to the reader, in a box at the end, with our advice.

Everything stands on the left edge, 1,376 px wide at most. Text runs no longer than 78 characters. Much space between two parts (72 px), little inside one.

## Type and colour

- Familjen Grotesk, and IBM Plex Mono only for names of commands and settings. Titles 36, 25 and 20 px, text 18 px, text in a box 17 px. Nothing under 16 px.
- Weight 600 for titles and for the one word that counts. No italics, no capitals for emphasis.
- Every colour is a name from `scripts/config-ui/public/tokens.css`. Never write a colour value.
- A colour means something: blue = belongs together, a share of a number, or tried. Green = good. Red = stops or is wrong. Yellow = look here, or a way back. All else is grey.
- A colour never stands alone. There is always a word beside it.

## Boxes and lines

- A box is one step or one thing: a name, one or two sentences, and at the bottom its mark.
- A dashed box is a step that only some have. It says when: "only when …".
- A grey line is the way, always with an arrow. A dashed line leads to a dashed box. A yellow dashed line goes back. A blue line joins two steps that belong together, and carries its words.
- No line crosses a box or a word.

## The three marks

Built, Tried, Not there yet: a full dot, a half dot, a dashed ring, each with its word. If only a part is built, the box has two marks: "For Himmel itself", "For your project". What is decided but not built is "Not there yet".

## Examples and numbers

- An example really happened. Say what was asked, show before and after side by side, and what came out. Pictures are real screenshots.
- An easy example alone is not enough when the thing is made for hard ones.
- At most three large numbers in a row, in words a person can check: "4 of 4", not "100 %". A bar only for a share.
- Below them: where the numbers come from and what they do not show.

## Narrow, light and dark

- Under 1,180 px steps stand two beside each other, under 760 px one below the other. The lines go away there, so the order must be clear without them: number the steps, and a dashed box says between which two it stands.
- A table becomes one block for each row, with the name of the column before each value.
- Dark is the start. Light has to work the same.
- Look at the page at 1,440 and at 500 px, in dark and in light, before you show it.

## What we do not do

- No shadows, glows, colour gradients, pictures for decoration, emoji or icons without a word.
- No animation, except a short video that is itself the example. It has a button to stop it.
- No boxes inside boxes, no rows of equal tiles where a table says it better.
- No ids and no paths in text for a person, no reasons and no history in the first sentences.
- No number that nobody can act on.

## One file to send

A page that is sent as one file carries its style sheets, fonts and pictures inside. Keep it under 1 MB, and take only the fonts that it uses.
