#!/bin/bash
#
# This is the spinner to show when things are being installed.
# Use start_spinner / stop_spinner (portable to macOS bash 3.2 and Linux).
#
spinner_pid=""
spinner() {
  local frames='-\|/'
  local i=0
  while :; do
    printf '%s\b%s' "${red}" "${frames:$i:1}"
    i=$(( (i + 1) % 4 ))
    sleep 0.2
  done
}
start_spinner() {
  # Only animate on an interactive terminal (avoids hangs/garbage when piped or logged)
  [ -t 1 ] || return 0
  spinner &
  spinner_pid=$!
}
# stop_spinner         - stop and erase the spinner (error paths / exit trap)
# stop_spinner DONE    - stop the spinner and show a bold green DONE in its place (success paths)
stop_spinner() {
  if [ -n "$spinner_pid" ]; then
    kill "$spinner_pid" > /dev/null 2>&1
    wait "$spinner_pid" > /dev/null 2>&1   # reap it so the script never waits on it later
    spinner_pid=""
    if [ "$1" = "DONE" ]; then
      printf '\b %s%sDONE%s' "${bold}" "${green}" "${textreset}"
    else
      printf '\b \b'
    fi
  fi
}
# Make sure the spinner never outlives the script (e.g. Ctrl-C or exit on error)
trap 'stop_spinner' EXIT
trap 'stop_spinner; exit 130' INT TERM
if [ $# -eq 0 ]
  then
 echo " Missing your Namespace"
 exit
fi 
#
# Save the NameSpace passed in and create the QMgr name. 
# If this is demo for cp4i-mq NS set the QMgr name.
#
if [ $# -eq 1 ]
  then
 export NAMESPACE=$1
  if [ $NAMESPACE == "cp4i-mq" ]
   then
    export QMName="ordersnew01"
    export QMInstance=$QMName
    else 
    number=$(echo "$NAMESPACE" | grep -o '[0-9.]*')
    export QMName="ordersnew$number"
    export QMInstance=$NAMESPACE"-"$QMName
  fi
 else 
 echo " To many arguments passed in"
 exit
fi
#
# Setup variables 
#
source mq.properties
textreset=$(tput sgr0) # reset the foreground colour
red=$(tput setaf 1)
green=$(tput setaf 2) 
yellow=$(tput setaf 3) 
bold=$(tput bold)
normal=$(tput sgr0)
#
# make sure you are logged onto the correct OpenShift Cluster
#
oc cluster-info > /dev/null 2>&1
if [ $? -eq 0 ];
  then
    OCP_CLUSTER=$(oc project | cut -d ' ' -f 6)
     echo "${bold}Your current Cluster:${textreset}"
     echo "$OCP_CLUSTER"
  else 
   {	
    echo "${red}[ERROR]${textreset}You are NOT login to a OCP cluster"
    echo "Login to your OCP cluster and rerun the script"
    exit 1
   }
 fi
#
# Check if this is the OCP cluster you are setting up
#	 
 while true; do
   read -p "${bold}Is this the cluster you are setting up? (Y/N)${textreset}" yn
   case $yn in
       [Yy]* ) break;;
       [Nn]* ) exit 1;;
       * ) echo "Please answer y or n.";;
   esac
 done
#
echo "-------------------------------------------"
echo "   Create your new order QMgr  "
echo "-------------------------------------------"
#
cat orders-new.template_yaml |
  sed -e "s#{{NAMESPACE}}#$NAMESPACE#g" -e "s#{{MQ_LICENSE}}#$MQ_LICENSE#g" -e "s#{{QMInstance}}#$QMInstance#g" -e "s#{{MQ_VERSION}}#$MQ_VERSION#g" -e "s#{{QMName}}#$QMName#g" > orders-new.yaml
oc apply -f orders-new.yaml  -n $NAMESPACE > /dev/null 2>&1
printf "[INFO] Install the ${bold}MQ instance ${normal}"
#
# Run the spinner in the background
start_spinner
#
    while true;
        do
           STATUS=`oc get QueueManager -n $NAMESPACE | grep ordersnew 2>&1`
           echo $STATUS | grep Running > /dev/null 2>&1
        if [ $? = 0 ]
         then
          stop_spinner DONE
          echo ""
          echo "${green}[INFO]${textreset} MQ is ready"
          break;
          else
            sleep 5
        fi
        done
        # Kill the spinner process
        stop_spinner
 #
echo "-------------------------------------------"
echo "   Create your payment app and deploy      "
echo "-------------------------------------------"
oc get deploy paymentgateway -n $NAMESPACE | grep 1/1 > /dev/null 2>&1
if [ $? = 0 ]
   then 
     echo "${green}[INFO]${textreset}  ${bold}Payment App${normal} already installed"
     else
     {
     printf " This will take a little time ..."
     printf " [INFO] Installing payment app ..."
#
# Run the spinner in the background
#
start_spinner
cd mq-app
./deploy.sh $NAMESPACE $QMInstance $QMName > /dev/null 2>&1
# Stop the spinner process
stop_spinner DONE
echo ""
  cd ..
  }
  fi
  
echo "-------------------------------------------"
echo "   Create your new order sink connector  "
echo "-------------------------------------------"
#
# Connectors run in the Confluent Connect cluster ($CONNECT_CLUSTER in $KAFKA_NAMESPACE)
# which talks to Kafka at $KAFKA_BOOTSTRAP
#
echo "Kafka bootstrap - $KAFKA_BOOTSTRAP  (namespace $KAFKA_NAMESPACE)"
#
# Start the sink from the latest message. auto.offset.reset only applies when the
# consumer group has no committed offsets, so delete the connector and its group first.
#
SINK_CONNECTOR="$NAMESPACE-mq-sink-connector"
SINK_GROUP="connect-$SINK_CONNECTOR"
oc delete connector $SINK_CONNECTOR -n $KAFKA_NAMESPACE --ignore-not-found --wait=true > /dev/null 2>&1
for attempt in 1 2 3 4 5 6 7 8 9 10 11 12
  do
    RESET=$(oc exec -n $KAFKA_NAMESPACE ${KAFKA_CLUSTER}-0 -c kafka -- kafka-consumer-groups --bootstrap-server $KAFKA_BOOTSTRAP --delete --group $SINK_GROUP 2>&1)
    if echo "$RESET" | grep -q -i -E "successful|does not exist|GroupIdNotFound"
      then
        echo "${green}[INFO]${textreset} Sink consumer group $SINK_GROUP reset - starting from the latest message"
        break
      fi
    if [ $attempt -eq 12 ]
      then
        echo "${yellow}[WARN]${textreset} Could not reset consumer group $SINK_GROUP - the sink may resume from its last offset"
      else
        sleep 5
      fi
  done
cat mq-sink.template_yaml |
  sed -e "s#{{NAMESPACE}}#$NAMESPACE#g;" -e "s#{{QMName}}#$QMName#g" -e "s#{{QMInstance}}#$QMInstance#g" -e "s#{{KAFKA_NAMESPACE}}#$KAFKA_NAMESPACE#g" -e "s#{{CONNECT_CLUSTER}}#$CONNECT_CLUSTER#g" > mq-sink.yaml
          
oc apply -f mq-sink.yaml  -n $KAFKA_NAMESPACE
##rm mq-sink.yaml

echo "-------------------------------------------"
echo "   Create your new order source connector  "
echo "-------------------------------------------"
#
if [ $NAMESPACE == "cp4i-mq" ]
   then
    TOPIC="MYDEMO.ORDER.PAYMENT"
    else
    TOPIC="${NAMESPACE^^}.ORDER.PAYMENT"
  fi
echo "Your topic name will be - $TOPIC"
#
# Confluent has auto.create.topics.enable=false so create the topic first
#
cat mq-topic.template_yaml |
  sed -e "s#{{NAMESPACE}}#${NAMESPACE,,}#g" -e "s#{{TOPIC}}#$TOPIC#g" -e "s#{{KAFKA_NAMESPACE}}#$KAFKA_NAMESPACE#g" -e "s#{{KAFKA_CLUSTER}}#$KAFKA_CLUSTER#g" > mq-topic.yaml

oc apply -f mq-topic.yaml  -n $KAFKA_NAMESPACE

cat mq-source.template_yaml |
  sed -e "s#{{NAMESPACE}}#$NAMESPACE#g" -e "s#{{TOPIC}}#$TOPIC#g"  -e "s#{{QMName}}#$QMName#g" -e "s#{{QMInstance}}#$QMInstance#g" -e "s#{{KAFKA_NAMESPACE}}#$KAFKA_NAMESPACE#g" -e "s#{{CONNECT_CLUSTER}}#$CONNECT_CLUSTER#g" > mq-source.yaml

oc apply -f mq-source.yaml  -n $KAFKA_NAMESPACE
##rm mq-sink.yaml
