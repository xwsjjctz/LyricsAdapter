// SPDX-License-Identifier: GPL-3.0-only
#import <Foundation/Foundation.h>
#import <Security/Security.h>
#import <node_api.h>
#import <unistd.h>

// Bind the anonymous pipe to our running Developer ID-signed SwiftUI parent.
// Looking up a path or accepting a bundle identifier from argv is insufficient.
static bool trustedParent(void) {
    SecCodeRef selfCode = NULL, parent = NULL;
    SecRequirementRef requirement = NULL;
    CFDictionaryRef info = NULL;
    pid_t pid = getppid();
    NSDictionary *attributes = @{(__bridge NSString *)kSecGuestAttributePid: @(pid)};
    bool trusted = false;
    if (pid > 1 && SecCodeCopySelf(kSecCSDefaultFlags, &selfCode) == errSecSuccess &&
        SecCodeCopySigningInformation(selfCode, kSecCSSigningInformation, &info) == errSecSuccess) {
        NSString *team = ((__bridge NSDictionary *)info)[(__bridge NSString *)kSecCodeInfoTeamIdentifier];
        if (team.length == 10 && [team rangeOfCharacterFromSet:
            [[NSCharacterSet alphanumericCharacterSet] invertedSet]].location == NSNotFound) {
            NSString *rule = [NSString stringWithFormat:
                @"anchor apple generic and identifier \"com.lyricsadapter.app\" and "
                 "certificate leaf[subject.OU] = \"%@\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists", team];
            trusted = SecRequirementCreateWithString((__bridge CFStringRef)rule, kSecCSDefaultFlags, &requirement) == errSecSuccess &&
                SecCodeCopyGuestWithAttributes(NULL, (__bridge CFDictionaryRef)attributes, kSecCSDefaultFlags, &parent) == errSecSuccess &&
                SecCodeCheckValidity(parent, kSecCSDefaultFlags, requirement) == errSecSuccess && getppid() == pid;
        }
    }
    if (requirement) CFRelease(requirement);
    if (parent) CFRelease(parent);
    if (info) CFRelease(info);
    if (selfCode) CFRelease(selfCode);
    return trusted;
}

NAPI_MODULE_INIT() {
    @autoreleasepool {
        napi_value result;
        napi_get_boolean(env, trustedParent(), &result);
        return result;
    }
}
