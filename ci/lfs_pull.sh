#!/usr/bin/env sh

for attempt in 1 2 3; do
	git lfs pull --include="$1"
	missing=$(git lfs ls-files --include="$1" | grep ' - ')
	if [ -z "$missing" ]; then
		exit 0
	fi
	sleep 5
done

echo "Still LFS pointers after $attempt attempts:"
echo "$missing"
exit 1
