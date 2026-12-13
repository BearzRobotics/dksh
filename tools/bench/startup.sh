#!/bin/sh
# Interactive startup: the shell reads its start-up files and prints a prompt, then ends at once.
# Run it as: tools/profile.sh tools/bench/startup.sh
i=0
while [ $i -lt 200 ]; do
	echo 'exit' | "${DKSH:-dksh}" -i >/dev/null 2>&1
	i=$((i + 1))
done
