using System.Windows;

namespace VibeEnvStudio.Views;

public partial class PasscodeDialog : Window
{
    public string Passcode => PasscodeInput.Password.Trim();

    public PasscodeDialog()
    {
        InitializeComponent();
        Loaded += (_, _) => PasscodeInput.Focus();
    }

    private void OnConfirmClick(object sender, RoutedEventArgs e)
    {
        if (string.IsNullOrWhiteSpace(Passcode)) return;
        DialogResult = true;
    }
}
