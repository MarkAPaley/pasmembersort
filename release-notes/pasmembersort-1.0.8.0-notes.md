**What's new in 1.0.8.0**

- Clearer note when an implementation section is left unchanged because a conditional block runs past its end, for example `{$IFDEF GTK2} … finalization … {$ELSE} … {$ENDIF}`. The note now gives the block's lines and says that an `initialization` or `finalization` part starts inside it. Before, it claimed the `{$ENDIF}` was missing. A `{$ENDIF}` that really is missing is still reported as before.
- pasmembersort's own source code is now sorted by pasmembersort before every release build.

Check a download with `sha256sum -c pasmembersort-1.0.8.0-SHA256SUMS.txt --ignore-missing`.
