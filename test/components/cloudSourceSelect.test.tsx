import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import CloudSourceSelect, { type CloudSourceOption } from '@/components/settings/sections/CloudSourceSelect';
import { isCloudProviderReady, pickCloudSource } from '@/components/settings/cloudSourceSelection';
import { createUnknownCloudSourceHealth, type CloudSourceHealth } from '@/services/cloud/cloudSourceHealth';
import type { SettingsTheme } from '@/components/settings/shared';
import i18n from '@/services/i18n';

// The real theme objects are built by a hook; the switcher only reads these fields.
const theme = {
  colors: {
    backgroundCard: '', backgroundCardHover: '', borderLight: '', primary: '', error: '',
    textPrimary: '', textSecondary: '', textMuted: '', glowColor: '',
  },
  isBrutalistTheme: false,
  rangeClassName: '',
  rangeStyle: () => ({}),
  inputStyle: {},
  inputFocus: () => {},
  inputBlur: () => {},
} as unknown as SettingsTheme;

const options: CloudSourceOption[] = [
  { value: 'webdav', label: i18n.t('settingsDialog.webdavTitle'), ready: true },
  { value: 'gdrive', label: i18n.t('settingsDialog.gdriveTitle'), ready: false },
];

describe('cloud source switcher', () => {
  it('shows the selected provider and marks a ready one with a check', () => {
    render(<CloudSourceSelect theme={theme} value="webdav" options={options} onChange={vi.fn()} />);
    const trigger = screen.getByRole('combobox', { name: i18n.t('settingsDialog.cloudSource') });
    expect(trigger).toHaveTextContent('123Pan');
    expect(trigger.querySelector('.settings-source__ready')).not.toBeNull();
  });

  it('lists both providers and checks only the ready one', () => {
    render(<CloudSourceSelect theme={theme} value="webdav" options={options} onChange={vi.fn()} />);
    fireEvent.click(screen.getByRole('combobox', { name: i18n.t('settingsDialog.cloudSource') }));
    const choices = screen.getAllByRole('option');
    expect(choices.map(choice => choice.querySelector('.settings-source__name')?.textContent)).toEqual(['123Pan', 'Google Drive']);
    expect(choices[0]).toHaveAttribute('aria-selected', 'true');
    expect(choices[0]!.querySelector('.settings-source__ready')).not.toBeNull();
    expect(choices[1]!.querySelector('.settings-source__ready')).toBeNull();
  });

  it('switches with the keyboard and closes on Escape', () => {
    const onChange = vi.fn();
    render(<CloudSourceSelect theme={theme} value="webdav" options={options} onChange={onChange} />);
    const trigger = screen.getByRole('combobox', { name: i18n.t('settingsDialog.cloudSource') });
    fireEvent.keyDown(trigger, { key: 'ArrowDown' });
    expect(trigger).toHaveAttribute('aria-expanded', 'true');
    fireEvent.keyDown(screen.getByRole('listbox'), { key: 'ArrowDown' });
    fireEvent.keyDown(screen.getByRole('listbox'), { key: 'Enter' });
    expect(onChange).toHaveBeenCalledWith('gdrive');
    expect(screen.queryByRole('listbox')).toBeNull();
    expect(trigger).toHaveFocus();
  });

  it('picks a provider with the mouse and closes when the click lands outside', () => {
    const onChange = vi.fn();
    render(<CloudSourceSelect theme={theme} value="webdav" options={options} onChange={onChange} />);
    fireEvent.click(screen.getByRole('combobox', { name: i18n.t('settingsDialog.cloudSource') }));
    fireEvent.click(screen.getByRole('option', { name: 'Google Drive' }));
    expect(onChange).toHaveBeenCalledWith('gdrive');
    expect(screen.queryByRole('listbox')).toBeNull();

    fireEvent.click(screen.getByRole('combobox', { name: i18n.t('settingsDialog.cloudSource') }));
    fireEvent.mouseDown(document.body);
    expect(screen.queryByRole('listbox')).toBeNull();
  });

  it('marks the active option for assistive technology as the arrow keys move', () => {
    render(<CloudSourceSelect theme={theme} value="webdav" options={options} onChange={vi.fn()} />);
    fireEvent.click(screen.getByRole('combobox', { name: i18n.t('settingsDialog.cloudSource') }));
    const listbox = screen.getByRole('listbox');
    const first = listbox.getAttribute('aria-activedescendant');
    expect(first).toBe(listbox.querySelector('[role="option"]')!.id);
    fireEvent.keyDown(listbox, { key: 'ArrowDown' });
    const second = listbox.getAttribute('aria-activedescendant');
    expect(second).toBe(screen.getAllByRole('option')[1]!.id);
    expect(second).not.toBe(first);
  });

  it('is not a choice while only one provider exists', () => {
    render(<CloudSourceSelect theme={theme} value="webdav" options={[options[0]!]} onChange={vi.fn()} />);
    expect(screen.queryByRole('combobox')).toBeNull();
    expect(screen.getByText('123Pan')).toBeInTheDocument();
    expect(screen.getByText(i18n.t('settingsDialog.cloudSource'))).toBeInTheDocument();
  });
});

describe('cloud source default', () => {
  const ready = { webdavConfigured: false, driveConfigured: false, driveAvailable: true };

  it('follows the only configured provider, otherwise 123Pan', () => {
    expect(pickCloudSource(ready)).toBe('webdav');
    expect(pickCloudSource({ ...ready, webdavConfigured: true })).toBe('webdav');
    expect(pickCloudSource({ ...ready, driveConfigured: true })).toBe('gdrive');
    expect(pickCloudSource({ webdavConfigured: true, driveConfigured: true, driveAvailable: true })).toBe('webdav');
  });

  it('never defaults to Drive where it has no panel', () => {
    expect(pickCloudSource({ ...ready, driveConfigured: true, driveAvailable: false })).toBe('webdav');
  });
});

describe('cloud source readiness', () => {
  const health = (status: CloudSourceHealth['status']): CloudSourceHealth => ({
    ...createUnknownCloudSourceHealth(), status,
  });

  it('needs a confirmed connection, not just stored configuration', () => {
    expect(isCloudProviderReady(true, health('connected'))).toBe(true);
    // Android parity: an unprobed source must not show the check yet.
    expect(isCloudProviderReady(true, health('unknown'))).toBe(false);
    expect(isCloudProviderReady(true, health('unreachable'))).toBe(false);
    expect(isCloudProviderReady(false, health('connected'))).toBe(false);
  });
});
