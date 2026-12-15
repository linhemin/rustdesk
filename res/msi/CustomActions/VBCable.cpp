#include "pch.h"
#include <cfgmgr32.h>
#include <devguid.h>
#include <msiquery.h>
#include <setupapi.h>
#include <newdev.h>
#include <string>

#pragma comment(lib, "cfgmgr32.lib")
#pragma comment(lib, "setupapi.lib")
#pragma comment(lib, "newdev.lib")

namespace {
constexpr wchar_t HardwareIds[] = L"VBAudioVACWDM\0";
constexpr wchar_t ServiceName[] = L"VBAudioVACMME";

struct DeviceList {
    HDEVINFO handle;
    ~DeviceList() {
        if (handle != INVALID_HANDLE_VALUE) SetupDiDestroyDeviceInfoList(handle);
    }
};

void LogResult(MSIHANDLE install, const wchar_t* message, DWORD error = ERROR_SUCCESS,
               INSTALLMESSAGE kind = INSTALLMESSAGE_INFO) {
    MSIHANDLE record = MsiCreateRecord(2);
    if (!record) return;
    MsiRecordSetStringW(record, 0, L"VB-CABLE: [1] (Win32 [2])");
    MsiRecordSetStringW(record, 1, message);
    MsiRecordSetInteger(record, 2, static_cast<int>(error));
    MsiProcessMessage(install, kind, record);
    MsiCloseHandle(record);
}

DWORD FindInstalledCable(bool& installed, bool& started) {
    DeviceList devices{SetupDiGetClassDevsW(&GUID_DEVCLASS_MEDIA, nullptr, nullptr, DIGCF_PRESENT)};
    if (devices.handle == INVALID_HANDLE_VALUE) return GetLastError();
    SP_DEVINFO_DATA device{sizeof(device)};
    for (DWORD index = 0; SetupDiEnumDeviceInfo(devices.handle, index, &device); ++index) {
        wchar_t service[256] = {};
        DWORD type = 0;
        if (SetupDiGetDeviceRegistryPropertyW(devices.handle, &device, SPDRP_SERVICE, &type,
                reinterpret_cast<BYTE*>(service), sizeof(service), nullptr) &&
            type == REG_SZ && _wcsicmp(service, ServiceName) == 0) {
            ULONG status = 0, problem = 0;
            installed = true;
            started = CM_Get_DevNode_Status(&status, &problem, device.DevInst, 0) == CR_SUCCESS &&
                (status & DN_STARTED) && !(status & DN_HAS_PROBLEM);
            return ERROR_SUCCESS;
        }
    }
    const DWORD error = GetLastError();
    return error == ERROR_NO_MORE_ITEMS ? ERROR_SUCCESS : error;
}
}

UINT __stdcall InstallVBCable(MSIHANDLE install) {
    bool installed = false, started = false;
    const DWORD detection = FindInstalledCable(installed, started);
    if (detection != ERROR_SUCCESS) {
        LogResult(install, L"could not check existing audio devices", detection, INSTALLMESSAGE_ERROR);
        return ERROR_INSTALL_FAILURE;
    }
    if (installed) {
        if (started) {
            LogResult(install, L"existing standard device found, installation skipped");
        } else {
            LogResult(install, L"existing device inactive. Check Device Manager or restart Windows before using the phone microphone.",
                      ERROR_NOT_READY, INSTALLMESSAGE_WARNING);
        }
        return ERROR_SUCCESS;
    }

    DWORD length = 0;
    wchar_t empty = 0;
    if (MsiGetPropertyW(install, L"CustomActionData", &empty, &length) != ERROR_MORE_DATA || !length)
        return ERROR_INSTALL_FAILURE;
    std::wstring inf(length + 1, L'\0');
    ++length;
    if (MsiGetPropertyW(install, L"CustomActionData", &inf[0], &length) != ERROR_SUCCESS)
        return ERROR_INSTALL_FAILURE;

    DeviceList devices{SetupDiCreateDeviceInfoList(&GUID_DEVCLASS_MEDIA, nullptr)};
    SP_DEVINFO_DATA device{sizeof(device)};
    if (devices.handle == INVALID_HANDLE_VALUE ||
        !SetupDiCreateDeviceInfoW(devices.handle, L"MEDIA", &GUID_DEVCLASS_MEDIA, nullptr,
            nullptr, DICD_GENERATE_ID, &device) ||
        !SetupDiSetDeviceRegistryPropertyW(devices.handle, &device, SPDRP_HARDWAREID,
            reinterpret_cast<const BYTE*>(HardwareIds), sizeof(HardwareIds)) ||
        !SetupDiCallClassInstaller(DIF_REGISTERDEVICE, devices.handle, &device)) {
        LogResult(install, L"could not register the virtual audio device", GetLastError(), INSTALLMESSAGE_ERROR);
        return ERROR_INSTALL_FAILURE;
    }

    BOOL reboot = FALSE;
    if (!UpdateDriverForPlugAndPlayDevicesW(nullptr, HardwareIds, inf.c_str(),
            INSTALLFLAG_NONINTERACTIVE, &reboot)) {
        const DWORD error = GetLastError();
        if (!SetupDiCallClassInstaller(DIF_REMOVE, devices.handle, &device)) {
            LogResult(install, L"could not remove the newly registered device", GetLastError());
        }
        LogResult(install, L"could not install the signed driver", error, INSTALLMESSAGE_ERROR);
        return ERROR_INSTALL_FAILURE;
    }
    if (reboot) MsiSetMode(install, MSIRUNMODE_REBOOTATEND, TRUE);
    installed = started = false;
    const DWORD result = FindInstalledCable(installed, started);
    if (reboot || !started) {
        LogResult(install, L"restart Windows before using the phone microphone, then check VB-CABLE in Device Manager.",
                  result == ERROR_SUCCESS ? ERROR_SUCCESS_REBOOT_REQUIRED : result, INSTALLMESSAGE_WARNING);
    } else {
        LogResult(install, L"signed standard device installed and started");
    }
    return ERROR_SUCCESS;
}
