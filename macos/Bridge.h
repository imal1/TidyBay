#pragma once
#include <stdbool.h>
#include <stddef.h>

typedef bool (*DiskTrashCallback)(const char *path, char *error, size_t capacity);
char *disk_call(const char *request, DiskTrashCallback trash);
void disk_release(char *response);
