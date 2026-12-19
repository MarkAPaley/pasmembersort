bundleme.sh now also builds pasmembersort-<version>-setup-win64.exe from
pasmembersort-setup.iss with Inno Setup under Wine. It installs per user
(or for all users) into its own folder, adds that folder to the PATH,
and uninstalls from Settings > Apps, taking it off the PATH again.
--publish links it on the GitLab release. README describes it.
