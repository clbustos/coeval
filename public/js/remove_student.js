$('#remove-student-modal').on('show.bs.modal', function (event) {
    const button = event.relatedTarget;
    if (!button || !button.dataset.removeStudentAction) {
        event.preventDefault();
        return;
    }

    const form = this.querySelector('form');
    form.action = button.dataset.removeStudentAction;
    form.elements.return_to.value = button.dataset.removeStudentReturn || '';
    form.querySelector('[data-remove-student-message]').textContent = button.dataset.removeStudentMessage;
    form.querySelector('button[type="submit"]').disabled = false;
});
