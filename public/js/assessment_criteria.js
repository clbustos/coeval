document.querySelectorAll('[data-assessment-criteria]').forEach(function (picker) {
    const orders = Array.from(picker.querySelectorAll('[data-criterion-order]'));

    picker.querySelectorAll('[data-criterion-toggle]:not(:disabled)').forEach(function (checkbox) {
        const order = checkbox.closest('tr').querySelector('[data-criterion-order]');
        checkbox.addEventListener('change', function () {
            order.disabled = !checkbox.checked;
            if (checkbox.checked && order.value === '') {
                const highest = orders.reduce(function (max, input) {
                    return !input.disabled && Number.isFinite(input.valueAsNumber)
                        ? Math.max(max, input.valueAsNumber) : max;
                }, 0);
                order.value = Math.min(highest + 1, Number(order.max));
            }
        });
    });
});
