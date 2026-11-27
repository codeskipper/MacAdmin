#!/bin/zsh
# Workspace ONE sensor: query type ZSH, response type STRING.
# The receipt, runtime and oahd process are independent indicators.

if ! arm64=$(/usr/sbin/sysctl -n hw.optional.arm64); then
    echo "Error: unable to determine hardware architecture" >&2
    exit 1
fi

case "$arm64" in
    0)
        echo "Not applicable (Intel)"
        exit 0
        ;;
    1)
        ;;
    *)
        echo "Error: unexpected hardware architecture result: $arm64" >&2
        exit 1
        ;;
esac

if ! receipts=$(/usr/sbin/pkgutil --pkgs); then
    echo "Error: unable to list package receipts" >&2
    exit 1
fi

receipt_status="missing"
for receipt in "${(@f)receipts}"; do
    if [[ "$receipt" == "com.apple.pkg.RosettaUpdateAuto" ]]; then
        receipt_status="present"
        break
    fi
done

if [[ -x /Library/Apple/usr/libexec/oah/runtime ]]; then
    runtime_status="present"
else
    runtime_status="not detected"
fi

if /usr/bin/pgrep -x oahd >/dev/null; then
    process_status="running"
else
    result=$?
    if [[ $result -ne 1 ]]; then
        echo "Error: unable to check oahd process (pgrep exit $result)" >&2
        exit 1
    fi
    process_status="not running"
fi

echo "Receipt: $receipt_status; runtime: $runtime_status; oahd: $process_status"
