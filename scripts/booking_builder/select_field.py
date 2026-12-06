def choose(page, field, value):
    control = page.locator(f'[data-field-name="{field}"]:visible')
    control.get_by_role("combobox").click()
    control.locator(f'[role="option"][data-value="{value}"]').click()
