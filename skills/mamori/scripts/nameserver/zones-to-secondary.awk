# Rewrites nsd.conf so every zone notifies and transfers to the secondary; with -v list=1 it lists the zones.
BEGIN {
    include = "include: \"/etc/nsd/nsd.conf.d/*.conf\""
    pattern = "    include-pattern: \"to-secondary\""
    if (!list) print include
}
list && /^zone:/ { zone = 1 }
list && zone && $1 == "name:" { gsub(/"/, "", $2); print $2; zone = 0 }
list { next }
$0 == include || $0 == pattern { next }
{ print }
/^[[:space:]]*zonefile:/ { print pattern }
