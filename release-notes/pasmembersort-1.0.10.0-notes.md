In a console window, lines wider than the window are word-wrapped to
fit, continuing indented: result lines by 4, [note] lines under their
text, the Command:/Directory: header under its value. A number stays
with the word after it, and a quoted path is never split. Redirected to
a file or a pipe, every line is written whole, as before.

Each file's result line now gives only the counts that aren't zero, in
plain words ("2 types sorted, 1 implementation run sorted"); the closing
Done: line still gives every count. README describes both.
