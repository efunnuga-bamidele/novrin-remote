// Lets the AppImage send mouse and keyboard on Linux: the rule of linux/60-novrin-remote.rules as one command, because an AppImage installs nothing.
export const RULE = "printf '%s\\n' 'KERNEL==\"uinput\", SUBSYSTEM==\"misc\", OPTIONS+=\"static_node=uinput\", TAG+=\"uaccess\"' | sudo tee /etc/udev/rules.d/60-novrin-remote.rules && sudo udevadm control --reload && sudo udevadm trigger";
