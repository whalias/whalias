# Write the Finder window layout for the Whalias disk image.
# Finder cannot be driven from this build, so the .DS_Store is written directly.
import sys
from datetime import datetime, timezone

import biplist
import ds_store
import mac_alias


def create_alias(volname, filename):
    volume = mac_alias.VolumeInfo(
        volname,
        datetime.now(timezone.utc),
        fs_type=mac_alias.ALIAS_HFS_VOLUME_SIGNATURE,
        disk_type=mac_alias.ALIAS_FIXED_DISK,
        attribute_flags=0,
        fs_id=bytes(2),
    )
    target = mac_alias.TargetInfo(
        mac_alias.ALIAS_KIND_FILE,
        filename,
        folder_cnid=0,
        cnid=0,
        creation_date=datetime.now(timezone.utc),
        creator_code=bytes(4),
        type_code=bytes(4),
        folder_name=volname,
        carbon_path="{}:{}".format(volname, filename),
    )
    return mac_alias.Alias(volume=volume, target=target)


def main():
    ds_path, volname, bgname, win_w, win_h, icon, app_x, app_y, drop_x, drop_y = sys.argv[1:]
    win_w, win_h = int(win_w), int(win_h)
    icon = float(icon)
    app_x, app_y = int(app_x), int(app_y)
    drop_x, drop_y = int(drop_x), int(drop_y)

    icvp = {
        "backgroundType": 2,
        "backgroundColorRed": 1.0,
        "backgroundColorGreen": 1.0,
        "backgroundColorBlue": 1.0,
        "backgroundImageAlias": biplist.Data(create_alias(volname, bgname).to_bytes()),
        "viewOptionsVersion": 1,
        "gridSpacing": 100.0,
        "gridOffsetX": 0.0,
        "gridOffsetY": 0.0,
        "scrollPositionY": 0.0,
        "arrangeBy": "none",
        "labelOnBottom": True,
        "showItemInfo": False,
        "showIconPreview": True,
        "iconSize": icon,
        "textSize": 13.0,
    }
    bwsp = {
        "WindowBounds": "{{200, 120}, {%d, %d}}" % (win_w, win_h),
        "ShowToolbar": False,
        "ShowPathbar": False,
        "ShowStatusBar": False,
        "ShowSidebar": False,
        "SidebarWidth": 0,
    }

    store = ds_store.DSStore.open(ds_path, "w+")
    store["."]["vSrn"] = ("long", 1)
    store["."]["icvl"] = ("type", "icnv")
    store["."]["icvp"] = icvp
    store["."]["bwsp"] = bwsp
    store["Whalias.app"]["Iloc"] = (app_x, app_y)
    store["Applications"]["Iloc"] = (drop_x, drop_y)
    store[bgname]["Iloc"] = (win_w + 200, 0)
    store.close()


if __name__ == "__main__":
    main()
