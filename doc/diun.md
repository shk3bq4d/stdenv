* https://crazymax.dev/diun/changelog/ # release
* https://crazymax.dev/diun/config/
* https://crazymax.dev/diun/config/regopts/
* https://crazymax.dev/diun/providers/file/ # watches
* https://github.com/crazy-max/diun

    - debug:
        var: lookup('template', git_root_dir  + '/ans/roles/sf-diun/templates/watches.yml.j2')


```sh
docker exec -it diun-schedule-1 diun image list
docker exec -it diun-schedule-1 diun image list --raw
docker exec -it diun-schedule-1 diun image inspect --raw
docker exec -it diun-schedule-1 diun image inspect --image=docker.io/zabbix/zabbix-server-mysql --raw
```
