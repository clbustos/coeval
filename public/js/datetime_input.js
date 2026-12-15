const assessmentDatetimeOrder = [
    'start_time_evaluation',
    'end_time_evaluation',
    'start_time_feedback',
    'end_time_feedback'
];

function fieldInput(field) {
    return document.getElementById(field);
}

function fieldNilCheckbox(field) {
    return document.getElementById(field + '_nil');
}

function syncDatetimeInput(checkbox) {
    const input = fieldInput(checkbox.dataset.datetimeField);
    if (!input) {
        return;
    }

    input.disabled = checkbox.checked;
    input.classList.toggle('collapse', checkbox.checked);
}

function syncProductFeedback(deadlines, separate) {
    const feedback = fieldInput('start_time_feedback');
    const checkbox = fieldNilCheckbox(feedback.id);
    checkbox.closest('.checkbox').hidden = separate;
    if (separate) {
        checkbox.checked = false;
        syncDatetimeInput(checkbox);
    }
    const fixed = deadlines.filter(input => !input.disabled && input.value);
    if (feedback.disabled || !fixed.length) return;

    // datetime-local stores wall-clock minutes in the course's time zone.
    const nextMinute = Math.max(...fixed.map(input => input.valueAsNumber)) + 60000;
    if (!feedback.value || feedback.valueAsNumber < nextMinute || feedback.value === feedback.dataset.autoStart) {
        feedback.valueAsNumber = nextMinute;
    }
    feedback.dataset.autoStart = feedback.valueAsNumber === nextMinute ? feedback.value : '';
}

function syncSchedule() {
    const separate = fieldInput('separate_product_deadlines')?.checked;
    const student = fieldInput('end_time_evaluation');
    const staff = fieldInput('end_time_staff_evaluation');
    if (staff) {
        const label = document.querySelector('label[for="end_time_evaluation"]');
        label.textContent = (separate ? label.dataset.student : label.dataset.common) + ':';
        staff.closest('.form-group').hidden = !separate;
        for (const input of [student, staff]) {
            const checkbox = fieldNilCheckbox(input.id);
            checkbox.closest('.checkbox').hidden = separate;
            if (separate) checkbox.checked = false;
            syncDatetimeInput(checkbox);
            input.required = separate;
        }
        staff.disabled = !separate;
    }

    let minimum = '';
    for (const field of assessmentDatetimeOrder) {
        const inputs = field === student.id && separate ? [student, staff] : [fieldInput(field)];
        for (const input of inputs) {
            input.min = minimum;
            if (!input.disabled && (input.value || field === 'start_time_feedback') && input.value < minimum) input.value = minimum;
        }
        if (staff && field === student.id) syncProductFeedback(inputs, separate);
        for (const input of inputs) {
            if (!input.disabled && input.value > minimum) minimum = input.value;
        }
    }
}

document.addEventListener('DOMContentLoaded', function() {
    document.querySelectorAll('.checkbox_to_datetime').forEach(syncDatetimeInput);
    document.querySelectorAll('.checkbox_to_datetime, .assessment-datetime, #separate_product_deadlines').forEach(input => {
        input.addEventListener('change', () => {
            if (input.classList.contains('checkbox_to_datetime')) syncDatetimeInput(input);
            if (input.id === 'separate_product_deadlines' && input.checked) {
                fieldInput('end_time_staff_evaluation').value = fieldInput('end_time_evaluation').value;
            }
            syncSchedule();
        });
    });
    syncSchedule();
});
