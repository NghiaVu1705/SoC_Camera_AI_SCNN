#include "eits/driver.h"

EitsError eits_driver_submit(const EitsAbstractDriver *driver, const EitsJob *job) {
    if (!driver || !driver->submit_job || !job || job->state != EITS_JOB_LOADING) return EITS_ERR_STATE;
    return driver->submit_job(driver->context, job);
}
EitsError eits_driver_request_demo_lamp(const EitsAbstractDriver *driver, const EitsLampCommand *command) {
    if (!driver || !driver->request_demo_lamp || !command || !command->sequence ||
        (unsigned)command->mode > (unsigned)EITS_LAMP_YELLOW_1) return EITS_ERR_STATE;
    return driver->request_demo_lamp(driver->context, command);
}
EitsError eits_driver_safe_boundary(const EitsAbstractDriver *driver, uint32_t epoch,
                                   uint64_t previous_sequence, EitsSafeBoundary *boundary) {
    EitsError error;
    if (!driver || !driver->read_boundary || !boundary) return EITS_ERR_STATE;
    error = driver->read_boundary(driver->context, boundary);
    if (error != EITS_OK) return error;
    if (boundary->config_epoch != epoch || boundary->sequence <= previous_sequence) return EITS_ERR_IDENTITY;
    if (!boundary->quiescent || !boundary->psum_owned || !boundary->weight_owned || !boundary->temporal_transaction_closed) return EITS_ERR_STATE;
    return EITS_OK;
}
